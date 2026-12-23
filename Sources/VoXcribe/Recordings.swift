import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

func durationText(_ d: Double) -> String {
  guard d > 0 else { return "—" }
  return d >= 3600 ? clockText(d) : String(clockText(d).suffix(5))
}
struct Clip: Identifiable {
  let id: URL
  var name: String { id.deletingPathExtension().lastPathComponent }
  var ext: String { id.pathExtension.uppercased() }
  var date: Date
  var fileSize: Int?
  var seconds = 0.0
  var source = "Файл"
  var missing = false
  var done = false
  var time: String { date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
  // A recording's file is created at export, sometimes hours after recording began.
  var mergeTime: String {
    let stamp = String(name.prefix(19))
    if name.dropFirst(19).first == " ", let start = Self.filenameTime.date(from: stamp),
      Self.filenameTime.string(from: start) == stamp {
      return "Начало " + Self.displayTime.string(from: start)
    }
    return "Файл создан " + Self.displayTime.string(from: date)
  }

  private static let filenameTime = formatter("yyyy-MM-dd HH-mm-ss")
  private static let displayTime = formatter("dd.MM.yyyy 'в' HH:mm:ss")
  private static func formatter(_ pattern: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = pattern
    return formatter
  }
  var day: String {
    if Calendar.current.isDateInToday(date) { return "Сегодня" }
    if Calendar.current.isDateInYesterday(date) { return "Вчера" }
    return date.formatted(.dateTime.day().month(.wide).year())
  }
  var glyph: String {
    missing
      ? "exclamationmark.triangle"
      : (source == "Микрофон"
        ? "mic.fill" : (source == "Система" ? "speaker.wave.2.fill" : "waveform"))
  }
  var ink: Color {
    missing ? .orange : (source == "Микрофон" ? .blue : (source == "Система" ? .purple : .teal))
  }
}

@MainActor final class Recordings: ObservableObject {
  private let defaults: UserDefaults
  private var index: RecordingIndex?
  private var metadata = [URL: RecordingIndex.Metadata]()
  private var pending = ArraySlice<URL>()
  private var loading = 0
  private var sectionsCache: (Date, [Clip], RecordingSections)?
  @Published private(set) var clips = [Clip]() { didSet { sectionsCache = nil } }
  var listing: (Date, [Clip], RecordingSections) {
    if let cache = sectionsCache, Calendar.current.isDateInToday(cache.0) { return cache }
    let list = query.isEmpty ? clips : clips.filter { $0.name.localizedCaseInsensitiveContains(query) }
    let result = (Date(), list, RecordingSections(list))
    sectionsCache = result
    return result
  }
  // Only saved files belong to selection, persistence and bulk actions.
  @Published var showingLive = false
  @Published var selection = [URL]() {
    didSet { if showingLive && !selection.isEmpty { showingLive = false } }
  }
  @Published var multi = false
  @Published var hover: URL?
  @Published var query = "" { didSet { sectionsCache = nil } }
  @Published var search = false
  @Published private(set) var processing: ProcessingTime?
  @Published var merging = false
  @Published var confirm = false {
    didSet { if confirm { cleanupAfterMerge = false } }
  }
  @Published var cleanupAfterMerge = false
  @Published var problem: String?
  @Published var playing: URL?
  let playhead = TranscriptPlayhead()
  private var periodic: Any?
  private var player: AVPlayer?
  private var playbackStatus: NSKeyValueObservation?
  private var observer: NSObjectProtocol?
  private var errorObserver: NSObjectProtocol?
  let movieJob = MovieJob()
  @Published var videoFor: URL?
  @Published var movieEditor: MovieEditor?
  private var movieChoices = [URL: MoviePreset]()

  func checkVideo(_ file: URL?) async {
    if let editor = movieEditor, editor.url == file { return }
    closeMovie()
    videoFor = nil
    guard let file, file.pathExtension.lowercased() == "m4a" else { return }
    let linked = texts[file.path]?.contains { $0.hasSuffix(".jitsi.mp4") } == true
    if linked {
      videoFor = file
    } else {
      let found = await Task.detached(priority: .utility) { MovieProject.hasVideo(file) }.value
      if found && !Task.isCancelled { videoFor = file }
    }
  }

  func showMovie(_ file: URL) {
    guard videoFor == file, editing?.saving != true else { return }
    stopPlayback()
    editing?.stop()
    let editor = MovieEditor(url: file, restoring: movieChoices[file])
    editor.playback.beforePlay = { [weak self] in self?.stopPlayback() }
    editor.changed = { [weak self] choice in self?.movieChoices[file] = choice }
    movieEditor = editor
  }

  func closeMovie() {
    movieEditor?.playback.pause()
    movieEditor = nil
  }

  func hasAudioEdits(_ file: URL) -> Bool {
    guard let editor = editing?.clip.id == file ? editing : drafts[file] else { return false }
    return !editor.history.isEmpty || !editor.omitted.isEmpty || editor.includeMix != editor.audio?.meetingMix
  }
  @Published var exporting = false
  @Published var editing: EditSession?
  @Published var includeArtifacts = false
  private var drafts: [URL: EditSession] = [:]
  func hideAudio() {
    closeMovie()
    guard let editor = editing, !editor.saving else { return }
    editor.stop()
    if hasAudioEdits(editor.clip.id) { drafts[editor.clip.id] = editor }
    editing = nil
  }

  func edit(_ clip: Clip) {
    closeMovie()
    guard editing?.saving != true, !deleting else { return }
    stopPlayback()
    if editing?.clip.id == clip.id { return }
    hideAudio()
    editing = drafts.removeValue(forKey: clip.id) ?? EditSession(clip: clip)
  }

  @Published var pendingTrash: RecordingTrash?
  @Published private(set) var deleting = false
  private var texts: [String: [String]]
  var current: Clip? { clips.first { $0.id == selection.first } }
  var total: Double { chosen.reduce(0) { $0 + $1.seconds } }
  var chosen: [Clip] {
    let byID = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
    return selection.compactMap { byID[$0] }
  }
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let legacy = defaults.dictionary(forKey: "transcripts") as? [String: String] ?? [:]
    texts =
      defaults.dictionary(forKey: "transcriptHistory") as? [String: [String]]
      ?? legacy.mapValues { [$0] }
    let paths = defaults.stringArray(forKey: "recordings") ?? []
    let appID = Bundle.main.bundleIdentifier ?? "test"
    if defaults === UserDefaults.standard {
      index = RecordingIndex(URL.applicationSupportDirectory.appending(path: "VoXcribe/\(appID).sqlite"))
    }
    if !defaults.bool(forKey: "catalogMigrated"), let db = index {
      if db.change(add: paths, replace: true) { defaults.set(true, forKey: "catalogMigrated") }
      else { index = nil }
    }
    let indexed = index?.load()
    if indexed == nil { index = nil }
    let rows = indexed ?? paths.reversed().map { ($0, nil as RecordingIndex.Metadata?) }
    var unique = Set<URL>()
    clips = rows.compactMap { path, info in
      let file = URL(fileURLWithPath: path)
      guard unique.insert(file).inserted else { return nil }
      metadata[file] = info
      return Clip(id: file, date: info?.date ?? Date(), fileSize: info?.size, seconds: info?.seconds ?? 0,
        source: info?.source ?? "Файл", done: texts[path]?.contains { $0.lowercased().hasSuffix(".txt") } == true)
    }
    selection = Array(clips.prefix(1).map(\.id))
    pending = clips.map(\.id)[...]
    pump()
  }
  func prioritize(_ url: URL) {
    guard let i = pending.firstIndex(of: url), i != pending.startIndex else { return }
    pending.swapAt(i, pending.startIndex)
  }
  private func pump() {
    while loading < 3, !pending.isEmpty {
      let file = pending.removeFirst()
      loading += 1
      let cached = metadata[file]
      Task {
        defer { loading -= 1; pump() }
        let info = await Self.inspect(file, cached)
        guard let i = clips.firstIndex(where: { $0.id == file }) else { return }
        var clip = clips[i]
        let done = transcript(file) != nil
        if let info {
          if cached?.modified == info.modified && cached?.size == info.size && !clip.missing && clip.done == done { return }
          metadata[file] = info
          index?.update(file.path, info)
          clip.date = info.date
          clip.fileSize = info.size
          clip.seconds = info.seconds
          clip.source = info.source
        }
        clip.missing = info == nil
        clip.done = done
        clips[i] = clip
      }
    }
  }
  nonisolated private static func inspect(_ file: URL, _ cached: RecordingIndex.Metadata?) async -> RecordingIndex.Metadata? {
    guard let values = try? file.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey,.creationDateKey]),
      let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
    if let cached, cached.size == size && cached.modified == modified { return cached }
    guard let media = try? await Media(file) else { return nil }
    let known = media.tracks.filter { Export.labels.contains($0.label) }
    let source = media.isMeeting ? "Jitsi Meet · дорожек: \(media.tracks.count)"
      : known.count == 2 ? "Оба источника" : (known.first?.label ?? "Файл")
    return .init(size: size, modified: modified, date: values.creationDate ?? modified,
      seconds: media.duration, source: source)
  }
  func transcript(_ file: URL) -> URL? {
    guard let path = texts[file.path]?.last(where: {
      $0.lowercased().hasSuffix(".txt") && FileManager.default.fileExists(atPath: $0)
    })
    else {
      return nil
    }
    return URL(fileURLWithPath: path)
  }
  func noteMeeting(for file: URL, videos: [URL] = []) {
    let artifacts = [Export.journalURL(for: file)] + videos.map {
      Export.videoURL(for: file, suffix: $0.lastPathComponent)
    }
    for url in artifacts where !texts[file.path, default: []].contains(url.path) {
      texts[file.path, default: []].append(url.path)
    }
    defaults.set(texts, forKey: "transcriptHistory")
  }
  func noteText(_ path: URL, for file: URL, paired: Bool = false) {
    let sidecar = TranscriptArchive.sidecar(path).path
    texts[file.path]?.removeAll { $0 == path.path || (paired && $0 == sidecar) }
    if paired { texts[file.path, default: []].append(sidecar) }
    texts[file.path, default: []].append(path.path)
    defaults.set(texts, forKey: "transcriptHistory")
    if let index = clips.firstIndex(where: { $0.id == file }) { clips[index].done = true }
  }
  private func persist(add: [String] = [], remove: [String] = []) {
    if index?.change(add: add, remove: remove) == true { return }
    if index != nil {
      index = nil
      defaults.set(false, forKey: "catalogMigrated")
      problem = "Индекс недоступен. Список временно сохранён в настройках."
    }
    defaults.set(clips.reversed().map { $0.id.path }, forKey: "recordings")
  }
  func add(_ file: URL, select: Bool = true) {
    if !clips.contains(where: { $0.id == file }) {
      clips.insert(Clip(id: file, date: Date(), done: transcript(file) != nil), at: 0)
      persist(add: [file.path])
      pending.insert(file, at: pending.startIndex)
      pump()
    }
    if !multi && (select || (selection.isEmpty && !showingLive)) {
      selection = [file]
      if select { query = "" }
    }
  }
  func select(_ clip: Clip) {
    guard !merging else { return }
    if multi {
      if selection.contains(clip.id) {
        selection.removeAll { $0 == clip.id }
      } else {
        selection.append(clip.id)
      }
    } else {
      selection = [clip.id]
    }
  }
  private var beforeSelection: URL?
  func chooseMany() {
    guard !merging else { return }
    if !multi {
      beforeSelection = current?.id
      showingLive = false
    }
    multi.toggle()
    if multi {
      selection = []
    } else {
      let restore = beforeSelection.flatMap { id in clips.first(where: { $0.id == id }) }
      selection = [selection.first ?? restore?.id ?? clips.first?.id].compactMap { $0 }
    }
  }
  func requestTrash(_ urls: [URL], job: Transcription, merged: RecordingTrash.File? = nil) {
    guard !urls.isEmpty, !merging, !deleting, !exporting else { return }
    guard job.allowsRemoval(urls) else {
      problem = "Сначала завершите транскрибацию или сохраните готовый текст."
      return
    }
    guard !movieJob.uses(urls) else {
      problem = "Дождитесь завершения сборки видео или отмените её."
      return
    }
    includeArtifacts = merged != nil
    do { pendingTrash = try RecordingTrash(urls, history: texts, merged: merged) } catch {
      problem = error.localizedDescription + " Недоступную запись можно убрать из списка."
    }
  }

  func trash(_ plan: RecordingTrash, includeArtifacts: Bool, job: Transcription) async {
    guard pendingTrash?.id == plan.id, !merging, !deleting, !exporting else { return }
    let urls = plan.sources.map(\.id)
    pendingTrash = nil
    guard job.allowsRemoval(urls) else {
      problem = "Сначала завершите транскрибацию или сохраните готовый текст."
      return
    }
    guard !movieJob.uses(urls + (includeArtifacts ? plan.artifacts.map(\.id) : [])) else {
      problem = "Эти файлы используются для сборки видео. Дождитесь завершения или отмените сборку."
      return
    }
    if includeArtifacts {
      // A new transcript or another owner may have appeared while the sheet was open.
      guard let current = try? RecordingTrash(urls, history: texts),
        current.artifacts == plan.artifacts
      else {
        problem = "Состав связанных файлов изменился. Повторите выбор."
        return
      }
    }
    processing = ProcessingTime()
    deleting = true
    defer {
      processing = nil
      deleting = false
    }
    stopIfLoaded(urls)
    let result = await plan.move(includeArtifacts: includeArtifacts)
    if let url = job.media?.url, result.removed.contains(url) { job.reset() }
    for url in result.removed { texts.removeValue(forKey: url.path) }
    defaults.set(texts, forKey: "transcriptHistory")
    forget(result.removed)
    if !multi && !showingLive && selection.isEmpty { selection = Array(clips.prefix(1).map(\.id)) }
    if !result.errors.isEmpty {
      problem = "Не удалось переместить в Корзину\n" + result.errors.joined(separator: "\n")
    }
  }

  private func stopIfLoaded(_ urls: [URL]) {
    if let asset = player?.currentItem?.asset as? AVURLAsset, urls.contains(asset.url) {
      stopPlayback()
    }
  }
  func forget(_ urls: [URL]) {
    if let editor = movieEditor, urls.contains(editor.url) { closeMovie() }
    for url in urls { movieChoices[url] = nil }
    if let editor = editing, urls.contains(editor.clip.id) {
      editor.stop()
      editing = nil
    }
    for url in urls { drafts.removeValue(forKey: url) }
    stopIfLoaded(urls)
    if let hover, urls.contains(hover) { self.hover = nil }
    clips.removeAll { urls.contains($0.id) }
    selection.removeAll { urls.contains($0) }
    if clips.isEmpty { multi = false }
    let removed = Set(urls)
    pending.removeAll { removed.contains($0) }
    for url in urls { metadata[url] = nil }
    persist(remove: urls.map(\.path))
  }
  func stopPlayback() {
    movieEditor?.playback.pause()
    playbackStatus = nil
    if let periodic { player?.removeTimeObserver(periodic) }
    periodic = nil
    playhead.move(to: 0, url: nil)
    player?.pause()
    player = nil
    playing = nil
    for token in [observer, errorObserver].compactMap({ $0 }) {
      NotificationCenter.default.removeObserver(token)
    }
    observer = nil
    errorObserver = nil
  }
  func setSpeed(_ speed: Float) {
    playhead.speed = speed
    if playing != nil { player?.rate = speed }
  }
  func seek(_ url: URL, to seconds: Double, play: Bool = false) {
    if play { movieEditor?.playback.pause() }
    guard let player, let item = player.currentItem, (item.asset as? AVURLAsset)?.url == url else {
      startPlayer(url, from: seconds, play: play)
      return
    }
    playhead.move(to: seconds, url: url)
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000),
      toleranceBefore: .zero, toleranceAfter: .zero)
    if play { playing = url; player.rate = playhead.speed }
  }
  func play(_ url: URL, from seconds: Double? = nil) {
    if let seconds {
      seek(url, to: seconds, play: true)
      return
    }
    movieEditor?.playback.pause()
    editing?.stop()
    if seconds == nil, let player, player.currentItem != nil,
      let asset = player.currentItem?.asset as? AVURLAsset,
      asset.url == url
    {
      if playing == url {
        player.pause()
        playing = nil
      } else {
        playing = url
        player.rate = playhead.speed
      }
      return
    }
    startPlayer(url, from: 0, play: true)
  }
  private func startPlayer(_ url: URL, from seconds: Double, play: Bool) {
    editing?.stop()
    stopPlayback()
    let item = AVPlayerItem(url: url)
    let active = AVPlayer(playerItem: item)
    player = active
    periodic = active.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
      [weak self, weak active] _ in
      MainActor.assumeIsolated {
        guard let self, let active, self.player === active else { return }
        let time = active.currentTime().seconds
        if time.isFinite { self.playhead.move(to: max(time,0), url: url) }
      }
    }
    observer = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in if self?.player?.currentItem === item { self?.stopPlayback() } }
    }
    errorObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        if self?.player?.currentItem === item {
          self?.stopPlayback()
          self?.problem = "Не удалось воспроизвести запись."
        }
      }
    }
    playbackStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      if item.status == .failed {
        Task { @MainActor in
          if self?.player?.currentItem === item {
            self?.stopPlayback()
            self?.problem = "Не удалось воспроизвести запись."
          }
        }
      }
    }
    seek(url, to: seconds, play: play)
  }
  func pick() {
    let panel = NSOpenPanel()
    panel.title = "Добавить файлы к выбору"
    panel.allowedContentTypes = [.audio, .movie, .video]
    panel.allowsMultipleSelection = true
    panel.level = .modalPanel
    if panel.runModal() == .OK {
      for url in panel.urls {
        add(url, select: false)
        if !selection.contains(url) { selection.append(url) }
      }
    }
  }
  func combine(in directory: URL, job: Transcription) {
    let inputs = selection
    guard !merging, !deleting, !exporting, inputs.count > 1 else { return }
    let cleanup = cleanupAfterMerge
    processing = ProcessingTime()
    merging = true
    Task {
      let result: URL
      let originals = cleanup ? (try? inputs.map(RecordingTrash.File.init)) : nil
      do {
        // The exporter verifies track count and duration before publishing the M4A.
        result = try await Merge.save(inputs, in: directory)
      } catch {
        processing = nil
        merging = false
        problem = error.localizedDescription
        return
      }
      multi = false
      add(result)
      processing = nil
      merging = false
      guard cleanup else { return }
      do {
        guard let originals else { throw Failure("Не удалось проверить исходники.") }
        try originals.forEach { try $0.validate() }
        let merged = try RecordingTrash.File(result)
        requestTrash(inputs, job: job, merged: merged)
      } catch {
        problem = "Запись объединена. Исходники оставлены на месте. " + error.localizedDescription
      }
    }
  }
}
