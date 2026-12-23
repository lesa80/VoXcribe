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
      alert.addButton(withTitle: "Отмена")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    let panel = NSSavePanel()
    panel.title = "Сохранить видео"
    panel.directoryURL = original.deletingLastPathComponent()
    panel.nameFieldStringValue = MovieExport.destination(for: original).lastPathComponent
    panel.allowedContentTypes = [.mpeg4Movie]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    start(movie, at: url)
  }

  func start(_ movie: MovieComposition, at url: URL) {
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
        try await MovieExport.save(movie, to: url) { [self] value in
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
    seek(seconds)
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
  @Published var expanded = Set<Int>()
  @Published var choosingSound = false
  @Published var selection = MovieSelection(order: [], enabled: [], voices: []) {
    didSet { prepare() }
  }
  private var preparation: Task<Void, Never>?
  private var resumeSelection: MoviePreset?
  var changed: ((MoviePreset) -> Void)?

  init(url: URL, restoring: MoviePreset?) {
    self.url = url
    resumeSelection = restoring
  }

  func load() async {
    guard project == nil else { return }
    loading = true
    problem = nil
    do {
      let source = try await MovieProject.load(url)
      try Task.checkCancellation()
      project = source
      var choice = source.initial
      if let saved = resumeSelection, saved.audio == source.audioFile, saved.journal == source.journalFile {
        choice = saved.selection
        choice.excluded.formUnion(source.initial.excluded)
      }
      expanded = Set(source.lanes.filter { $0.parts.contains { $0.issue != nil } }.map(\.id))
      selection = choice
    } catch {
      if !Task.isCancelled {
        problem = error.localizedDescription
        loading = false
      }
    }
  }

  func reload() async {
    preparation?.cancel()
    project = nil
    movie = nil
    playback.replace(nil)
    await load()
  }

  private func prepare() {
    guard let project else { return }
    let preset = MoviePreset(audio: project.audioFile, journal: project.journalFile, selection: selection)
    resumeSelection = preset
    changed?(preset)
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
