import SwiftUI

enum LiveWidgetMode: String { case closed, chat, captions }

@MainActor final class LiveTranscript: ObservableObject {
  @Published private(set) var running = false
  @Published private(set) var lines: [LiveLine] = []
  @Published private(set) var issue: String?
  @Published private(set) var delayed = false
  @Published var highlighted: LiveLine?
  @Published var personalMic = false
  private(set) var folder: URL?
  private(set) var meeting = false
  private(set) var model = SpeechModel.giga
  private var language = "ru"
  private var economy = false
  private var clock = 0.0
  private var labels = [Int: String]()
  private var engine: LiveSpeech?
  private var nextRead = 0.0
  private var pending = 0
  private var hasDrafts = false
  private var used = false
  private let defaults = UserDefaults.standard
  private var completed: [URL: (task: Task<Void, Never>?, model: SpeechModel, personal: Bool, used: Bool)] = [:]
  private var draining: Task<Void, Never>?
  private let binary: URL?

  init(binary: URL? = Bundle.main.executableURL) {
    self.binary = binary
  }

  func begin(_ folder: URL, meeting: Bool, automatic: Bool) {
    self.folder = folder
    self.meeting = meeting
    labels = meeting ? [:] : [0: "Микрофон", 1: "Система"]
    clock = 0
    lines = []
    hasDrafts = false
    highlighted = nil
    personalMic = false
    issue = nil
    delayed = false
    pending = 0
    used = false
    let key = meeting ? "liveMeeting" : automatic ? "liveAuto" : "liveManual"
    let choice = defaults.string(forKey: "liveModel").flatMap(SpeechModel.init(rawValue:))
    model = choice ?? .giga
    self.language = model.recognitionLanguage()
    economy = defaults.bool(forKey: "tinyEconomy")
    if defaults.object(forKey: key) as? Bool ?? !automatic { enable(true) }
  }

  func enable(_ enabled: Bool) {
    guard let folder, enabled != running else { return }
    issue = nil
    delayed = false
    if enabled {
      guard let binary, binary.lastPathComponent == "VoXcribe", model != .vad, model.installed else {
        issue = "Установите \(model.title) в настройках расшифровки."
        return
      }
      engine = LiveSpeech(folder: folder, model: model, language: language, start: clock, binary: binary, economy: economy)
      nextRead = 0
      used = true
    } else {
      drain()
    }
    running = enabled
  }

  func tick(_ seconds: Double, names: [Int: String]? = nil) {
    clock = seconds
    guard let engine, seconds >= nextRead else { return }
    if pending > 0 {
      if seconds - nextRead > 3 && !delayed { delayed = true }
      return
    }
    if let names { labels = names }
    nextRead = seconds + 0.4
    submit(engine, flush: false)
  }

  func pause(_ seconds: Double, names: [Int: String]?) {
    clock = seconds
    if let names { labels = names }
    if let engine { submit(engine, flush: true) }
  }

  private func submit(_ reader: LiveSpeech, flush: Bool, done: (() -> Void)? = nil) {
    pending += 1
    reader.read(labels: labels, meeting: meeting, until: clock, flush: flush,
                partials: defaults.object(forKey: "livePartial") as? Bool ?? true) { [weak self] update in
      defer { done?() }
      guard let self, folder == reader.folder else { return }
      pending -= 1
      if !update.added.isEmpty || !update.drafts.isEmpty || hasDrafts {
        hasDrafts = !update.drafts.isEmpty
        let next = (lines.filter { !$0.draft } + update.added + update.drafts).sorted { $0.start < $1.start }
        if next != lines { lines = next }
      }
      if update.issue != nil && engine == nil { issue = update.issue }
      if engine === reader {
        if delayed != (update.lag >= 3) { delayed = update.lag >= 3 }
        if let error = update.issue {
          running = false
          issue = error
          engine = nil
        }
      }
    }
  }

  private func drain() {
    guard let reader = engine else { return }
    engine = nil
    reader.finishSoon()
    let stream = AsyncStream<Void>.makeStream()
    submit(reader, flush: true) { stream.continuation.finish() }
    draining = Task { for await _ in stream.stream {} }
  }

  func end(_ folder: URL, seconds: Double? = nil) {
    guard self.folder == folder else { return }
    if let seconds { clock = seconds }
    drain()
    if used || personalMic { completed[folder] = (draining, model, personalMic, used) }
    draining = nil
    self.folder = nil
    running = false
    highlighted = nil
    lines = []
  }

  func discard(_ folder: URL) { completed[folder] = nil }

  func finishText(_ folder: URL, _ file: URL) async throws -> (used: Bool, track: Int?, archive: TranscriptArchive?) {
    let info = completed.removeValue(forKey: folder)
    await info?.task?.value
    let journal = folder.appendingPathComponent(LiveSpeech.journal)
    let exists = FileManager.default.fileExists(atPath: journal.path)
    guard exists || info?.personal == true else { return (info?.used == true,nil,nil) }
    let media = try await Media(file)
    let mic = info?.personal == true ? media.tracks.first { $0.chatRole == .microphone }?.id : nil
    guard exists else { return (info?.used == true,mic,nil) }
    let participants = media.tracks.filter { MeetingLabel.isParticipant($0.label) }
    let data = try Data(contentsOf: journal)
    let chunks = data.split(separator: 10).compactMap { bytes -> Chunk? in
      guard let line = try? JSONDecoder().decode(LiveLine.self, from: Data(bytes)),
            line.start < media.duration else { return nil }
      let index = line.track - 2
      let track = participants.indices.contains(index) ? participants[index]
        : media.tracks.first { $0.label == line.name }
      guard let track else { return nil }
      return Chunk(time: line.start, end: min(media.duration, line.end), track: track.id,
                   label: media.label(for: track), text: line.text, words: line.words)
    }.sorted { $0.time < $1.time }
    guard !chunks.isEmpty else { throw Failure("Не удалось прочитать реплики записи.") }
    var archive = TranscriptArchive(engine: info?.model.rawValue ?? "live", duration: media.duration, segments: chunks)
    archive.versionName = "Во время записи"
    return (true,mic,archive)
  }
}

extension Session {
  func revealLive() {
    conference.showMain?()
    guard mayPreviewTracks else { return }
    showRecordings?()
    transcription.showLive()
  }

  func startLive(_ folder: URL, meeting: Bool = false, automatic: Bool = false) {
    live.begin(folder, meeting: meeting, automatic: automatic)
    if live.running && UserDefaults.standard.bool(forKey: "liveOpen") {
      recorderWidgetEnabled = true
      liveWidget = .chat
    }
  }

  func finishProject(_ stage: ProjectStage, file: URL, recovery: URL, follow: Bool) async throws {
    var project = try await stage.describe(file)
    var liveError: Error?
    var used = false
    do {
      let result = try await live.finishText(recovery, file)
      if let mic = result.track { project.info.personal.insert(mic) }
      if let archive = result.archive {
        let url = try project.directory("Transcripts").appendingPathComponent("Live.txt")
        try archive.save(archive.original, to: url)
        try project.register(url, paired: true, archive: archive)
      }
      used = result.used
    } catch { liveError = error }
    let saved = try stage.publish(project)
    recordings.register(saved, select: follow)
    let refine = UserDefaults.standard.object(forKey: "liveRefine") as? Bool ?? true
    transcription.enqueueSaved(saved.audio, refine: used ? refine : nil)
    if let liveError { problem = "Проект сохранён. Не удалось сохранить живую транскрипцию. " + liveError.localizedDescription }
    else { try? FileManager.default.removeItem(at: recovery) }
  }
}
