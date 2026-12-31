import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// A recording can change while its export continues. Only the frozen composition
// and its input files belong to the background operation.
@MainActor final class MovieJob: ObservableObject {
  @Published private(set) var clock: ProcessingTime?
  @Published private(set) var percent = 0
  @Published private(set) var output: URL?
  @Published private(set) var problem: String?
  @Published private(set) var cancelling = false
  private var task: Task<Void, Never>?
  private var inputs = Set<URL>()
  var busy: Bool { clock != nil }
  func uses(_ urls: [URL]) -> Bool { !inputs.isDisjoint(with: urls) }
  func cancel() {
    guard busy else { return }
    cancelling = true
    task?.cancel()
  }
  func dismiss() { output = nil; problem = nil }

  func save(_ movie: MovieComposition, original: URL, hasEdits: Bool) {
    guard !busy else { return }
    if hasEdits {
      let alert = NSAlert()
      alert.messageText = "Использовать исходный звук?"
      alert.informativeText = "Несохранённые правки аудио останутся в редакторе. В MP4 войдёт звук из исходного M4A."
      alert.addButton(withTitle: "Продолжить")
      alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    let panel = NSSavePanel()
    panel.title = "Сохранить видео"
    panel.message = "MP4 · " + movie.presentation.style.encoding.codec.rawValue + " · ≈ " + bytesText(movie.estimatedBytes)
    let folder = ProjectFolder.find(original)
    panel.directoryURL = (try? folder?.directory("Exports")) ?? original.deletingLastPathComponent()
    panel.nameFieldStringValue = MovieExport.destination(for: original, srt: movie.presentation.style.subtitles == .srt).lastPathComponent
    if let folder { panel.nameFieldStringValue = folder.info.title.replacingOccurrences(of: "/", with: "-") + ".mp4" }
    panel.allowedContentTypes = [.mpeg4Movie]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      // NSSavePanel already confirmed the MP4. A sibling SRT is outside that consent.
      guard let approved = try MovieExport.afterSavePanel(movie, at: url, confirmSRT: { srt in
        let alert = NSAlert()
        alert.messageText = "Заменить файл субтитров «\(srt.lastPathComponent)»?"
        alert.informativeText = "Этот файл уже есть в папке. При отмене видео и субтитры останутся без изменений."
        alert.addButton(withTitle: "Заменить")
        alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
      }) else { return }
      start(movie, at: url, replacing: approved)
    } catch {
      dismiss()
      problem = error.localizedDescription
    }
  }

  private func start(_ movie: MovieComposition, at url: URL, replacing approved: [RecordingTrash.File]) {
    guard !busy else { return }
    dismiss()
    inputs = Set(movie.inputs.map(\.id))
    percent = 0
    clock = ProcessingTime()
    let token = UUID()
    generation = token
    task = Task {
      defer {
        clock = nil
        cancelling = false
        inputs.removeAll()
        task = nil
      }
      do {
        try await MovieExport.save(movie, to: url, replacing: approved) { [self] value in
          Task { @MainActor in
            guard self.generation == token else { return }
            self.percent = max(self.percent, value)
          }
        }
        output = url
      } catch {
        if !Task.isCancelled { problem = error.localizedDescription }
      }
    }
  }
  private var generation = UUID()
}

@MainActor final class MoviePlayer: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var seconds = 0.0
  @Published private(set) var playing = false
  @Published private(set) var issue: String?
  private var observer: Any?
  private var status: NSKeyValueObservation?
  private var end: NSObjectProtocol?
  private var failure: NSObjectProtocol?
  private var duration = 0.0
  var beforePlay: (() -> Void)?
  var initialPosition: Double?

  init() {
    observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) {
      [weak self] time in
      MainActor.assumeIsolated {
        guard let self, self.playing, time.seconds.isFinite else { return }
        self.seconds = min(self.duration, max(0, time.seconds))
      }
    }
  }
  deinit {
    if let observer { player.removeTimeObserver(observer) }
    if let end { NotificationCenter.default.removeObserver(end) }
    if let failure { NotificationCenter.default.removeObserver(failure) }
  }
  func pause() {
    player.pause()
    playing = false
  }
  func replace(_ movie: MovieComposition?) {
    pause()
    status = nil
    if let end { NotificationCenter.default.removeObserver(end) }
    if let failure { NotificationCenter.default.removeObserver(failure) }
    issue = nil
    player.replaceCurrentItem(with: nil)
    guard let movie else { return }
    duration = movie.duration
    let item = AVPlayerItem(asset: movie.asset)
    item.videoComposition = movie.video
    item.audioMix = movie.audio
    player.replaceCurrentItem(with: item)
    status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      guard item.status == .failed else { return }
      Task { @MainActor in
        guard let self, self.player.currentItem === item else { return }
        self.pause()
        self.issue = item.error?.localizedDescription ?? "Не удалось воспроизвести видео."
      }
    }
    end = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
      object: item, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.pause()
          if let self { self.seconds = self.duration }
        }
      }
    failure = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
      object: item, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.pause()
          self?.issue = "Не удалось воспроизвести фрагмент. Проверьте исходники."
        }
      }
    seek(initialPosition ?? seconds)
    initialPosition = nil
  }
  func seek(_ value: Double) {
    seconds = min(max(0, value), duration)
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000),
      toleranceBefore: .zero, toleranceAfter: .zero)
  }
  func toggle() {
    if playing { pause(); return }
    guard player.currentItem != nil else { return }
    beforePlay?()
    if seconds >= duration { seek(0) }
    player.play()
    playing = true
  }
}

// A lane or voice number is meaningful only for this exact pair of input files.
struct ProjectCut: Codable {
  let selection: MovieSelection
  let preferences: MoviePreferences
  let title: String
  let custom: Bool

  func valid(for source: MovieProject) -> Bool {
    let choice = selection
    return preferences.valid && choice.order.sorted() == source.initial.order.sorted()
      && choice.enabled.isSubset(of: Set(choice.order)) && choice.voices.isSubset(of: source.initial.voices)
      && choice.excluded.isSubset(of: Set(source.parts.map(\.id))) && title.count <= 512
  }
}

struct MoviePreset {
  let audio: RecordingTrash.File
  let journal: RecordingTrash.File
  let selection: MovieSelection
}

@MainActor final class MovieEditor: ObservableObject {
  let url: URL
  let playback = MoviePlayer()
  @Published private(set) var project: MovieProject?
  @Published private(set) var movie: MovieComposition?
  @Published private(set) var problem: String?
  @Published private(set) var loading = true
  @Published private(set) var timeline: MovieTimeline?
  // Per-project text must not be copied to global export preferences.
  @Published var titleOverride = MovieTitleOverride() {
    didSet {
      if let project, titleOverride != oldValue {
        if folder != nil { saveProjectCut() }
        else { titleOverride.save(for: project.audioFile, to: defaults) }
      }
    }
  }
  @Published var expanded = Set<Int>()
  @Published var choosingSound = false
  @Published var choosingCompression = false
  @Published var selection = MovieSelection(order: [], enabled: [], voices: []) {
    didSet {
      if selection.layout != preferences.layout || selection.height != preferences.height || selection.fps != preferences.fps {
        preferences = MoviePreferences(style: preferences.style, layout: selection.layout,
          height: selection.height, fps: selection.fps)
      }
      if oldValue.sound != selection.sound || oldValue.voices != selection.voices {
        updateCaptions()
        analyzeVoices()
      }
      prepare()
    }
  }
  var versions = [URL]()
  var chatVersion: URL?
  @Published var pinnedText: URL?
  var pin: ((URL?) -> Void)?
  func chooseVersion(_ path: URL?) {
    pinnedText = path
    pin?(path)
    if let next = path ?? chatVersion { changeText(next) }
    else {
      captionTask?.cancel()
      transcript = nil
      textIssue = nil
      availableText = .empty
      updateCaptions()
    }
  }
  @Published private(set) var transcript: URL?
  private var captionTask: Task<Void,Never>?
  func changeText(_ url: URL) {
    guard let project else { return }
    captionTask?.cancel()
    transcript = url
    availableText = .empty
    updateCaptions()
    textIssue = "Читаем версию…"
    captionTask = Task {
      do {
        let next = try await MovieCaptions.load(url,media:project.media)
        try Task.checkCancellation()
        availableText = next
        textIssue = nil
        updateCaptions()
        showCC = style.overlay != .chat && (style.subtitles == .embedded || style.subtitles == .srt)
        analyzeVoices()
      } catch {
        if !Task.isCancelled { textIssue = error.localizedDescription }
      }
    }
  }
  private var availableText = MovieCaptions.empty
  @Published private(set) var captions = MovieCaptions.empty
  @Published private(set) var textIssue: String?
  @Published private(set) var audioIssue: String?
  @Published private(set) var analyzing = false
  @Published var appearance = false
  @Published var showCC = false
  var dragOrigin: CGPoint?
  var exampleTime: Double? {
    if style.overlay == .speakers {
      return tracks.compactMap { levels[$0.id]?.firstSound }.min().map { $0 + 0.08 }
    }
    if style.needsText, let first = captions.lines.first {
      return Double(first.start + min(100, (first.end - first.start) / 2)) / 1000
    }
    return nil
  }
  private let defaults: UserDefaults
  @Published private var preferences: MoviePreferences {
    didSet {
      if preferences != oldValue {
        if folder != nil { saveProjectCut() }
        else { preferences.save(to: defaults) }
      }
    }
  }
  var style: MovieStyle {
    get { preferences.availableStyle(hasText: canUseText) }
    set {
      let previous = style
      guard previous != newValue else { return }
      preferences.updateStyle(newValue, hasText: canUseText)
      if style.needsAudio != previous.needsAudio { analyzeVoices() }
    }
  }
  private var levels = [Int: MovieVoice]()
  private var analysis: Task<Void, Never>?
  private var tracks: [Track] {
    guard let project else { return [] }
    return selection.sound == .all ? project.voices : project.soundTracks(selection)
  }
  var canSeparate: Bool { tracks.count > 1 }
  var canUseText: Bool { !captions.lines.isEmpty }
  var presentation: MoviePresentation {
    let included = tracks
    var heading = project?.heading
    if titleOverride.enabled {
      let text = titleOverride.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
      heading?.name = text.isEmpty ? "Запись" : text
    }
    return MoviePresentation(style: style,
      voices: style.needsAudio ? included.compactMap { levels[$0.id] } : [],
      captions: style.needsText ? captions : .empty,
      extraTracks: style.separate && included.count > 1 ? included : [], heading: heading)
  }
  var ready: Bool {
    movie != nil && (textIssue == nil || (pinnedText == nil && textIssue != "Читаем версию…")) && !analyzing && audioIssue == nil && (!style.needsText || canUseText)
  }
  func snapshot() -> MovieComposition? {
    guard ready, var result = movie else { return nil }
    result.presentation = presentation
    if style.needsText { result.inputs += captions.files }
    return result
  }

  private func updateCaptions() {
    captions = availableText.selected(selection)
    if !canUseText { showCC = false }
  }

  private func analyzeVoices() {
    analysis?.cancel()
    analyzing = false
    audioIssue = nil
    guard let project, style.needsAudio else { return }
    let remaining = tracks.filter { levels[$0.id] == nil }
    guard !remaining.isEmpty else { return }
    analyzing = true
    analysis = Task { [weak self] in
      do {
        for track in remaining {
          let voice = try await MovieVoice.read(project.media, track: track)
          try Task.checkCancellation()
          self?.levels[voice.id] = voice
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.audioIssue = "Не удалось прочитать уровни голоса. " + error.localizedDescription
      }
      self?.analyzing = false
    }
  }

  private func remember() {
    guard let project else { return }
    if folder != nil { saveProjectCut(); return }
    let preset = MoviePreset(audio: project.audioFile, journal: project.journalFile,
      selection: selection)
    resumeSelection = preset
    changed?(preset)
  }

  deinit { analysis?.cancel(); preparation?.cancel() }
  private var preparation: Task<Void, Never>?
  private var folder: ProjectFolder?
  private func saveProjectCut() {
    guard let folder, project != nil else { return }
    do {
      let url = try folder.directory("Edit").appendingPathComponent("video.json")
      let cut = ProjectCut(selection: selection, preferences: preferences,
        title: titleOverride.text, custom: titleOverride.enabled)
      try JSONEncoder().encode(cut).write(to: url, options: .atomic)
    } catch { problem = "Монтаж не сохранён. " + error.localizedDescription }
  }
  private var resumeSelection: MoviePreset?
  var changed: ((MoviePreset) -> Void)?

  init(url: URL, restoring: MoviePreset?, transcript: URL? = nil, defaults: UserDefaults) {
    self.defaults = defaults
    preferences = MoviePreferences.load(from: defaults)
    self.transcript = transcript
    self.url = url
    resumeSelection = restoring
    folder = ProjectFolder.find(url)
  }

  func load() async {
    guard project == nil else { return }
    loading = true
    problem = nil
    do {
      var source = try await MovieProject.load(url)
      if let folder { source.heading.name = folder.info.title }
      try Task.checkCancellation()
      availableText = .empty
      textIssue = nil
      if let transcript {
        do { availableText = try await MovieCaptions.load(transcript, media: source.media) }
        catch { textIssue = "Не удалось прочитать расшифровку. " + error.localizedDescription }
      }
      try Task.checkCancellation()
      var choice = source.initial
      titleOverride = .load(for: source.audioFile, original: source.heading.name, from: defaults)
      if let folder {
        titleOverride.text = folder.info.customTitle ?? source.heading.name
        titleOverride.enabled = folder.info.useCustomTitle ?? false
        let url = folder.root.appendingPathComponent("Edit/video.json")
        if FileManager.default.fileExists(atPath: url.path) {
          guard try RecordingTrash.File(url).size < 4_194_304,
                let cut = try? JSONDecoder().decode(ProjectCut.self, from: Data(contentsOf: url)), cut.valid(for: source)
          else { throw Failure("Сохранённый монтаж не соответствует дорожкам. Проверьте Edit/video.json.") }
          preferences = cut.preferences
          choice = cut.selection
          choice.excluded.formUnion(source.initial.excluded)
          titleOverride.enabled = cut.custom
          titleOverride.text = cut.title
        }
      }
      if folder == nil, let saved = resumeSelection, saved.audio == source.audioFile, saved.journal == source.journalFile {
        choice = saved.selection
        choice.excluded.formUnion(source.initial.excluded)
      }
      expanded = Set(source.lanes.filter { $0.parts.contains { $0.issue != nil } }.map(\.id))
      preferences.apply(to: &choice)
      project = source
      selection = choice
      updateCaptions()
      showCC = style.overlay != .chat && (style.subtitles == .embedded || style.subtitles == .srt)
      if !analyzing { analyzeVoices() }
    } catch {
      if !Task.isCancelled {
        problem = error.localizedDescription
        loading = false
      }
    }
  }

  func reload() async {
    preparation?.cancel()
    analysis?.cancel()
    levels.removeAll()
    project = nil
    movie = nil
    playback.replace(nil)
    await load()
  }

  private func prepare() {
    guard let project else { return }
    remember()
    preparation?.cancel()
    playback.replace(nil)
    movie = nil
    let choice = selection
    let plan = project.timeline(choice)
    timeline = plan
    loading = false
    guard plan.shots.contains(where: { !$0.images.isEmpty }) else {
      problem = "Выберите доступный видеоисточник."
      return
    }
    guard !project.soundTracks(choice).isEmpty else {
      problem = "Выберите дорожку в меню «Звук»."
      return
    }
    problem = nil
    loading = true
    preparation = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 80_000_000)
        let result = try await MovieComposition.build(project, choice)
        guard !Task.isCancelled, let self else { return }
        movie = result
        playback.replace(result)
        loading = false
      } catch {
        if !Task.isCancelled {
          self?.loading = false
          self?.problem = error.localizedDescription
        }
      }
    }
  }
}
