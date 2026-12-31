import Combine
import SwiftUI

struct ConnectOptions: Codable {
  var available = false
  var automatic = false
  var launch = false
  var monitor = true
  var own = true
  var backup = true
  var mix = true
  var grace = 60

  static func restored(_ data: Data?) -> Self {
    guard let data, var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    // Old installations required both switches. Never activate an old dormant preference.
    if let old = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      old["armed"] as? Bool == false { value.automatic = false }
    return value
  }
}

struct BrowserPerson: Codable, Identifiable, Equatable {
  var id: String
  var name: String
  var muted: Bool
  var available: Bool
  var role: String?
  var local: Bool { id == "self" }
}
struct BrowserEvent: Decodable {
  var type: String
  var n: Int
  var version: String?
  var canReload: Bool?
  var telemostEnabled: Bool?
  var site: String?
  var meeting: String?
  var metadata: JitsiRoom?
  var people: [BrowserPerson]?
  var issue: String?
  var backend: String?
  var token: String?
  var id: String?
  var seq: Int?
  var time: Double?
  var pcm: String?
  var kind, stream, bytes, avcc, videoIssue: String?
  var key, last, done: Bool?
  var tabIssue: String?
  var width, height, part, generation: Int?
}

struct MeetingMeter {
  var wave = Waveform()
  var rms: Float = 0
  var last: Double = 0
  var seq: Int?
  var delayMS = 0
  var late = 0
  var gaps = 0
  var packets = 0
  mutating func accept(_ sequence: Int, power: Float, now: Double) {
    if let seq, sequence > seq + 1 { gaps += min(100000, sequence - seq - 1) }
    seq = sequence
    rms = power
    last = now
    packets += 1
  }
}

@MainActor final class Conference: ObservableObject {
  private weak var owner: Session?
  private let transport = ConnectPort()
  var showMain: (() -> Void)?
  @Published var options = ConnectOptions.restored(UserDefaults.standard.data(forKey: "connectOptions")) {
    didSet {
      if !options.available && options.automatic { options.automatic = false }
      UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "connectOptions")
      configureLaunch()
      updateTimer()
      if !isTelemost && !options.available && room != nil && !recording { clearMeeting() }
      if !isTelemost && options.automatic && !oldValue.automatic {
        blockedAfterError = nil
        skipAutoStart = false
        maybeStart()
      }
      owner?.objectWillChange.send()
    }
  }
  // Keep this preference separate from the meeting options stored in recording journals.
  @Published private(set) var ignoringJitsi = UserDefaults.standard.bool(forKey: "ignoreJitsi")
  var followsJitsi: Bool {
    get { !ignoringJitsi }
    set { setIgnoringJitsi(!newValue) }
  }
  @Published private(set) var telemostAvailable = ConnectInstaller.hasTelemost
  @Published private(set) var isTelemost = false
  @Published var followsTelemost = !UserDefaults.standard.bool(forKey: "ignoreTelemost") {
    didSet {
      UserDefaults.standard.set(!followsTelemost, forKey: "ignoreTelemost")
      configureLaunch()
      if !followsTelemost && isTelemost && !recording { clearMeeting() }
      owner?.objectWillChange.send()
    }
  }
  @Published var telemostAuto = UserDefaults.standard.bool(forKey: "telemostAuto") {
    didSet {
      UserDefaults.standard.set(telemostAuto, forKey: "telemostAuto")
      if isTelemost && telemostAuto && !oldValue {
        blockedAfterError = nil
        skipAutoStart = false
        maybeStart()
      }
      owner?.objectWillChange.send()
    }
  }
  var activeSite: JitsiSite { isTelemost ? .telemost : site }
  var automatic: Bool { isTelemost ? telemostAuto : options.automatic }
  var anyAvailable: Bool { options.available || telemostAvailable }
  var monitorsJitsi: Bool { options.available && followsJitsi && !site.host.isEmpty }
  var monitorsTelemost: Bool { telemostAvailable && followsTelemost }
  private var acceptsMeetings: Bool { isTelemost ? monitorsTelemost : monitorsJitsi }

  func setIgnoringJitsi(_ ignore: Bool) {
    guard !recording, ignore != ignoringJitsi else { return }
    ignoringJitsi = ignore
    UserDefaults.standard.set(ignore, forKey: "ignoreJitsi")
    configureLaunch()
    if !isTelemost && ignore && room != nil { clearMeeting() }
    owner?.objectWillChange.send()
  }

  @Published var telemostSources = VideoOptions.restored(key: "telemostVideo").sources.subtracting([.speaker]) {
    didSet {
      let selected = VideoOptions(sources: telemostSources)
      UserDefaults.standard.set(try? JSONEncoder().encode(selected), forKey: "telemostVideo")
      if isTelemost { selectVideo(previous: oldValue) }
    }
  }
  var activeVideo: VideoOptions {
    var settings = video
    if isTelemost { settings.sources = telemostSources }
    return settings
  }
  @Published var video = VideoOptions.restored() {
    didSet {
      UserDefaults.standard.set(try? JSONEncoder().encode(video), forKey: "jitsiVideo")
      if !isTelemost { selectVideo(previous: oldValue.sources) }
    }
  }
  private func selectVideo(previous: Set<VideoSource>) {
    let sources = activeVideo.sources
    guard recording, let capture = transport.video, previous != sources else { return }
    capture.select(sources)
    if previous.contains(.tab) != sources.contains(.tab) { tabProblem = "" }
    encoderErrors.formIntersection(sources)
    updateVideoStatus(capture.snapshot())
    snapshot("video")
  }
  @Published private(set) var tabSize = ""
  @Published private(set) var tabProblem = ""
  var tabLive: Bool { !tabSize.isEmpty }
  @Published private(set) var videoCounts = [VideoSource: Int]()
  @Published private(set) var videoErrors = Set<VideoSource>()
  private var encoderErrors = Set<VideoSource>()
  var videoCount: Int { videoCounts.values.reduce(0, +) }

  private func updateVideoStatus(_ status: MeetingVideo.Snapshot? = nil) {
    let size = status?.tabSize ?? ""
    let counts = status?.counts ?? [:]
    let errors = (status?.errors ?? []).union(encoderErrors)
    if tabSize != size { tabSize = size }
    if videoCounts != counts { videoCounts = counts }
    if videoErrors != errors { videoErrors = errors }
  }

  private var finishing = [String: MeetingVideo]()
  private static let videoVersion = "1.5.0"
  var needsVideoUpdate: Bool {
    outdated || (!version.isEmpty && version.compare(Conference.videoVersion, options: .numeric) == .orderedAscending)
  }
  @Published private(set) var site = ConnectInstaller.site
  @Published var draft = ConnectInstaller.site
  @Published var editingSite = false
  @Published var showHelp = false
  @Published var siteError = ""
  @Published private(set) var reloadNeeded = false
  @Published private(set) var updateError = ""
  private var installedVersion = ConnectInstaller.installedVersion
  private var legacy: Bool { installedVersion == "1.0.0" }
  private var outdated: Bool {
    installedVersion?.compare(Conference.videoVersion, options: .numeric) == .orderedAscending
  }
  private var lastReloadRequest: Double?
  @Published private var automaticReload = false
  var online: Bool { !reloadNeeded && !version.isEmpty && uptime - lastContact < 6 }
  @Published private(set) var prepared = ConnectInstaller.prepared
  @Published private(set) var version = ""
  @Published var copied = false
  @Published var expanded = Set<String>()
  @Published var message = ""
  @Published var warning = ""
  @Published private(set) var people = [BrowserPerson]()
  @Published private(set) var recording = false
  @Published private(set) var lost = false
  @Published private(set) var backend = ""
  @Published var backupLive = false
  @Published private(set) var room: String?
  @Published var issue = ""
  private(set) var meters = [String: MeetingMeter]()
  private var sessionToken = ""
  private var blockedAfterError: String?
  // Chrome refreshes the roster continuously. A refusal applies to the entire visit.
  @Published private(set) var skipAutoStart = false
  private var lastRoom = 0.0
  private var joinedAt = Date()
  private var details = JitsiRoom()
  private var rawPeople = [BrowserPerson]()
  private var journal: JitsiJournal?
  @Published private(set) var roomTitle = ""
  var recordingTitle: String { roomTitle.isEmpty ? activeSite.title : roomTitle }

  nonisolated static func safeTitle(_ title: String?) -> String {
    guard let title, !title.contains("://") else { return "" }
    let invalid = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
      .union(CharacterSet(charactersIn: "/:\\?*<>|\"#"))
    let clean = title.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: " ")
      .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    var result = ""
    for c in clean {
      guard result.utf8.count + c.utf8.count <= 128 else { break }
      result.append(c)
    }
    return result.trimmingCharacters(in: .whitespaces)
  }
  private var lastContact = 0.0
  private var lastAdvertised = false
  private var startTime = 0.0
  private(set) var slots = [String: Int]()
  private(set) var labels = [Int: String]()
  private var labelsByID = [String: String]()
  private var sourceNames = [String: String]()
  private var ticker: Timer?
  private(set) var maxBatch = 0
  var canStart: Bool {
    guard let owner else { return false }
    return acceptsMeetings && connected && !recording && owner.phase == .idle
      && !owner.asking && owner.pendingAutoStop == nil
  }
  var connected: Bool { room != nil && !lost }
  var selfLevel: Float { meters["self"]?.rms ?? 0 }
  var backup: Bool { options.backup }
  private var uptime: Double { ProcessInfo.processInfo.systemUptime }
  var count: Int { people.filter { $0.available && (!$0.local || options.own) }.count }
  var status: String {
    if !anyAvailable { return "Интеграция выключена" }
    if !monitorsJitsi && !monitorsTelemost { return "Встречи игнорируются" }
    if lost { return backupLive ? "Нет связи · пишется резерв" : "Нет связи со встречей" }
    if connected {
      if owner?.pendingAutoStop != nil { return "Подтвердите остановку в VoXcribe" }
      if !recording && skipAutoStart { return "Автозапуск пропущен" }
      if owner?.meetingOffer != nil { return "Выберите режим в VoXcribe" }
      if !recording && !canStart { return "Дождитесь завершения записи" }
      if isTelemost { return "Телемост · аудиопотоков: \(count)" }
      return "В комнате · участников: \(people.count)"
    }
    if !prepared { return "Настроить расширение" }
    if outdated { return "Обновите расширение" }
    if reloadNeeded { return automaticReload ? "Обновление VoXcribe Connect" : "Перезагрузите расширение" }
    return online ? "Chrome на связи · ждём входа" : "Нет связи с расширением"
  }
  var browserStatus: String {
    if !prepared { return "Расширение не подготовлено" }
    if outdated { return "Доступно обновление VoXcribe Connect" }
    if reloadNeeded {
      if automaticReload {
        if room != nil { return "Обновится после встречи" }
        if owner?.phase != .idle { return "Обновится после записи" }
        return "Обновление в Chrome…"
      }
      return "Между звонками нажмите ⟳ на карточке VoXcribe Connect в Chrome"
    }
    if version.isEmpty { return "Ожидаем подключения" }
    return online
      ? "Есть связь · версия \(version)" : "Последний отклик · версия \(version)"
  }
  func bind(_ session: Session) {
    owner = session
    if prepared {
      // Keep the existing bridge usable if staging the new extension fails.
      do {
        if try ConnectInstaller.updateIfNeeded() {
          installedVersion = ConnectInstaller.installedVersion
        }
      } catch {
        updateError = "Не удалось обновить VoXcribe Connect. \(error.localizedDescription)"
      }
      do {
        try ConnectInstaller.registerHost()
        try listen()
      } catch { message = error.localizedDescription }
    }
    updateTimer()
  }
  private func updateTimer() {
    if !anyAvailable { ticker?.invalidate(); ticker = nil; return }
    guard ticker == nil, owner != nil else { return }
    let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    timer.tolerance = 0.04
    ticker = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private func listen() throws {
    try transport.listen { [weak self] in self?.receive($0) ?? Data() }
    configureLaunch()
  }
  func configureLaunch() {
    guard prepared else { return }
    let markers = [(ConnectInstaller.launch, monitorsJitsi),
                   (ConnectInstaller.root.appending(path: "launch-telemost"), monitorsTelemost)]
    for (url, monitored) in markers {
      do {
        if options.launch && monitored {
          try Data().write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
          try FileManager.default.removeItem(at: url)
        }
      } catch { message = error.localizedDescription }
    }
  }
  func editSite(_ edit: Bool) {
    draft = site
    siteError = ""
    editingSite = edit
  }

  func install(update: Bool = false, addTelemost: Bool = false) {
    guard !recording else { return }
    do {
      let next = (addTelemost || update) ? site : try draft.validated()
      let replace = addTelemost || update || !prepared || next.key != site.key
      if replace {
        try ConnectInstaller.install(site: next, telemost: addTelemost || telemostAvailable)
        telemostAvailable = ConnectInstaller.hasTelemost
        reloadNeeded = prepared
        installedVersion = ConnectInstaller.installedVersion
        updateError = ""
        automaticReload = false
        lastReloadRequest = nil
        prepared = true
        clearMeeting()
        version = ""
        message = ""
        showHelp = true
      }
      UserDefaults.standard.set(next.name, forKey: "jitsiSiteName")
      site = next
      editSite(false)
      if !addTelemost && !update { options.available = true }
      updateTimer()
      if replace {
        try listen()
        try ConnectInstaller.openChrome()
      }
      owner?.objectWillChange.send()
    } catch {
      if !addTelemost && (editingSite || !prepared) {
        siteError = error.localizedDescription
      } else {
        message = error.localizedDescription
      }
    }
  }
  func check() {
    do {
      try ConnectInstaller.registerHost()
      try listen()
      version = ""
      message = "Проверяем связь с Chrome…"
    } catch { message = error.localizedDescription }
  }
  func start() {
    guard canStart else { return }
    owner?.record(meeting: true)
  }
  func settings() {
    UserDefaults.standard.set(3, forKey: "settingsPage")
    owner?.showingSettings = true
  }
  func setAuto(_ on: Bool) {
    if isTelemost { telemostAuto = on } else { options.automatic = on }
  }
  func keepOrdinaryRecording() {
    skipAutoStart = true
    owner?.objectWillChange.send()
  }
  func showStreams() {
    guard let owner, room != nil, owner.meetingContext, !owner.busy else { return }
    owner.transcription.showLive()
    if owner.recordings.showingLive { owner.showRecordings?() }
  }
  func warn(_ text: String) { if warning != text { warning = text } }
  func begin(_ rec: Recorder) throws {
    skipAutoStart = false
    slots.removeAll()
    labels.removeAll()
    meters.removeAll()
    transport.audio.route(nil, reset: true)
    maxBatch = 0
    warning = ""
    startTime = 0
    if backup { labels[1] = MeetingLabel.backup }
    recording = true
    if let room {
      transport.setVideo(MeetingVideo(folder: rec.folder, site: activeSite.key, room: room, options: activeVideo))
    }
    let site = activeSite
    var savedOptions = options
    savedOptions.available = true
    savedOptions.automatic = automatic
    journal = JitsiJournal(sessionID: room ?? "", site: site.title, host: site.host,
      server: site.server, extensionVersion: version, observedAt: joinedAt,
      startedAt: rec.startedAt, options: savedOptions)
    try syncTracks(rec)
    snapshot("start")
  }
  private func snapshot(_ event: String) {
    guard let rec = owner?.recorder, recording else { return }
    journal?.capture(event, time: rec.seconds, room: details, people: rawPeople,
      backend: backend, issue: issue, warning: tabProblem.isEmpty ? warning : tabProblem, backupLive: backupLive)
  }
  func saveJournal(_ rec: Recorder) throws {
    guard var journal else { return }
    journal.capture("stop", time: rec.seconds, room: details, people: rawPeople,
      backend: backend, issue: issue, warning: tabProblem.isEmpty ? warning : tabProblem, backupLive: backupLive)
    journal.endedAt = Date()
    journal.duration = rec.seconds
    journal.participantTracks = slots.compactMapValues { labels[$0] }
    if isTelemost {
      for (id, name) in labelsByID where id.hasPrefix("r-video-") {
        journal.participantTracks[id] = MeetingLabel.telemost + name
      }
    }
    if let video = transport.video {
      let status = video.snapshot()
      if !status.options.sources.isEmpty { journal.video = status.options }
      journal.videoClips = status.clips
      finishing[rec.folder.path] = video
    }
    try journal.write(to: rec.folder)
  }
  func finalizeVideo(in folder: URL) async -> Bool {
    guard let batch = finishing.removeValue(forKey: folder.path) else { return true }
    return await batch.waitForFiles()
  }
  func resume() {
    snapshot(startTime == 0 ? "recording" : "resume")
    sessionToken = UUID().uuidString
    startTime = uptime
    routeAudio()
    for key in Array(meters.keys) { meters[key]?.seq = nil }
  }
  func suspend() {
    if !sessionToken.isEmpty { snapshot("pause") }
    transport.audio.route(nil)
    transport.video?.suspend()
    tabProblem = ""
    encoderErrors.removeAll()
    updateVideoStatus()
    sessionToken = ""
    backupLive = false
  }
  func preventRetry(afterFailureIn id: String) { blockedAfterError = id }
  func ended(preventRetry: Bool = false) {
    suspend()
    blockedAfterError = preventRetry ? room : nil
    recording = false
    transport.setVideo(nil)
    journal = nil
    slots.removeAll()
    labels.removeAll()
    owner?.objectWillChange.send()
  }
  private func clearMeeting(keepPreview: Bool = false) {
    people = []
    meters = [:]
    room = nil
    lost = false
    backend = ""
    issue = ""
    roomTitle = ""
    details = JitsiRoom()
    rawPeople = []
    blockedAfterError = nil
    skipAutoStart = false
    isTelemost = false
    voiceNames = [:]
    labelsByID = [:]
    sourceNames = [:]
    expanded.removeAll()
    if !keepPreview { owner?.roomChanged() }
    if !keepPreview && owner?.recordings.showingLive == true && owner?.hasActiveRecording == false {
      owner?.transcription.backToList()
    }
    owner?.objectWillChange.send()
  }
  private func maybeStart() {
    guard automatic, !skipAutoStart, blockedAfterError != room else { return }
    start()
  }
  private func tick() {
    let recent = online
    if recent != lastAdvertised {
      lastAdvertised = recent
      objectWillChange.send()
    }
    guard room != nil else { return }
    let now = uptime
    if now - lastRoom > 4 && !lost {
      lost = true
      snapshot("disconnected")
      transport.video?.suspend()
      tabProblem = ""
      encoderErrors.removeAll()
      updateVideoStatus()
      transport.audio.route(nil)
      owner?.objectWillChange.send()
    }
    if now - lastRoom > Double(options.grace) {
      if recording { owner?.finish() }
      clearMeeting()
      return
    }
    if recording {
      if let video = transport.video {
        let snapshot = video.snapshot()
        updateVideoStatus(snapshot)
        if snapshot.failed { warn("Часть видеокадров потеряна. Проверьте свободное место и нагрузку.") }
      }
      let (updates, failure, batch) = transport.audio.snapshot()
      maxBatch = batch
      if let failure { warn(failure); owner?.pause(); return }
      for (id, var stats) in updates {
        stats.wave = meters[id]?.wave ?? Waveform()
        meters[id] = stats
      }
      if owner?.phase == .recording && !lost && now - startTime > 5
        && people.contains(where: {
          $0.available && !$0.muted && (!$0.local || options.own)
            && now - (meters[$0.id]?.last ?? startTime) > 5
        })
      {
        if issue.isEmpty {
          issue = "Один из активных потоков не передаёт звук. Проверьте дорожки и резерв."
        }
      }
      guard owner?.phase == .recording else { return }
      guard owner?.windowVisible() == true else { return }
      for key in Array(meters.keys) {
        guard var meter = meters[key] else { continue }
        if now - meter.last > 0.22 { meter.rms = 0 }
        meter.wave.append(meter.rms)
        meters[key] = meter
      }
      objectWillChange.send()
    }
  }
  private func syncTracks(_ recorder: Recorder) throws {
    for p in people where (!p.local || options.own) && (p.available || slots[p.id] != nil) {
      if slots[p.id] == nil {
        guard slots.count < 128 else {
          warn("Достигнут предел дорожек встречи.")
          continue
        }
        slots[p.id] = slots.count + 2
      }
      if let i = slots[p.id] { labels[i] = (isTelemost ? MeetingLabel.telemost : MeetingLabel.prefix) + p.name }
    }
    try recorder.setMeeting(names: labels, mix: options.mix, int16: true)
    routeAudio()
  }
  private var voiceNames = [String: String]()
  func renameVoice(_ id: String, to name: String) {
    guard isTelemost, rawPeople.contains(where: { $0.id == id && $0.role == "voice" }) else { return }
    let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
    voiceNames[id] = cleaned.isEmpty ? nil : cleaned
    people = roster(rawPeople)
    if recording, let rec = owner?.recorder {
      do { try syncTracks(rec) } catch { warn(error.localizedDescription) }
    }
  }

  private func roster(_ list: [BrowserPerson]) -> [BrowserPerson] {
    var seen = Set<String>()
    return list.compactMap { item in
      var p = item
      guard p.local || (p.id.hasPrefix("r-") && p.id.count <= 128),
        seen.insert(p.id).inserted
      else { return nil }
      let raw = String(
        (voiceNames[p.id] ?? p.name).components(separatedBy: .controlCharacters).joined(separator: " ")
          .replacingOccurrences(of: " — ", with: " – ").trimmingCharacters(
            in: .whitespacesAndNewlines
          ).prefix(80))
      if sourceNames[p.id] != raw && (!raw.isEmpty || labelsByID[p.id] == nil) {
        let base = p.local ? MeetingLabel.localName : raw.isEmpty ? "Участник" : raw
        var n = 1
        var name = base
        // Telemost tiles are video sources. A manually named audio track
        // may share their label, but two audio tracks must remain distinct.
        let videoTile = isTelemost && p.id.hasPrefix("r-video-")
        while (!p.local
          && [MeetingLabel.localName, "Микрофон", "Система", "Микс", MeetingLabel.backup, MeetingLabel.mix, MeetingLabel.telemostMix].contains(
            name))
          || labelsByID.contains(where: {
            !videoTile && $0.key != p.id && $0.value == name && !(isTelemost && $0.key.hasPrefix("r-video-"))
          })
        {
          n += 1
          name = base + " (\(n))"
        }
        labelsByID[p.id] = name
        sourceNames[p.id] = raw
      }
      p.name = labelsByID[p.id] ?? "Участник"
      return p
    }
  }
  private func update(_ event: BrowserEvent, telemost: Bool) throws {
    guard telemost ? monitorsTelemost : monitorsJitsi,
      let id = event.meeting, UUID(uuidString: id) != nil,
      let items = event.people, items.count <= 128, let owner
    else { return }
    guard room != id || isTelemost == telemost else { return }
    let fresh = room != id
    if fresh {
      if recording { return }
      clearMeeting(keepPreview: true)
      isTelemost = telemost
      room = id
      joinedAt = Date()
    }
    lastRoom = uptime
    let reconnected = lost
    lost = false
    if let metadata = event.metadata { details = metadata }
    if let title = [details.subject, details.displayName, details.name].map(Self.safeTitle).first(where: { !$0.isEmpty }),
      roomTitle != title { roomTitle = title }
    rawPeople = items
    people = roster(items)
    backend = event.backend ?? ""
    issue =
      (event.issue ?? "").isEmpty
      ? ""
      : event.issue == "suspended"
        ? "Нажмите внутри окна звонка, чтобы Chrome разрешил обработку звука."
        : "Не удалось подключить аудио встречи."
    if fresh { owner.roomChanged() }
    if recording, let rec = owner.recorder {
      if !sessionToken.isEmpty && activeVideo.sources.contains(.tab) {
        let problem = switch event.tabIssue {
        case "encoder": "Chrome не смог закодировать вкладку. Попробуйте 720p."
        case "timeout": "Нет кадров вкладки. Снова откройте VoXcribe Connect на вкладке встречи."
        case "access", "wrongTab": "Для записи видео нажмите значок VoXcribe Connect на вкладке встречи."
        case "capture": "Захват не начался. Снова откройте VoXcribe Connect на вкладке встречи."
        case "stopped": "Захват вкладки прерван. Снова откройте VoXcribe Connect на вкладке встречи."
        default: ""
        }
        if tabProblem != problem { tabProblem = problem }
      }
      if !sessionToken.isEmpty {
        let issues = (event.videoIssue ?? "").split(separator: ",")
        encoderErrors = Set(issues.compactMap { VideoSource(rawValue: String($0)) }).intersection(activeVideo.sources)
        if !encoderErrors.isEmpty || issues.contains("video") { warn("Не удалось закодировать один из видеопотоков.") }
      }
      try syncTracks(rec)
      snapshot(reconnected ? "reconnected" : "update")
    }
    if fresh && options.monitor && owner.mayPreviewTracks { showStreams() }
    maybeStart()
    owner.objectWillChange.send()
  }
  private func routeAudio() {
    guard !sessionToken.isEmpty, let room, !lost, let recorder = owner?.recorder else { return }
    transport.video?.route(sessionToken, names: labelsByID, seconds: recorder.seconds)
    let active = Set(people.filter { $0.available && !$0.muted && (!$0.local || options.own) }.map(\.id))
    transport.audio.route(.init(site: activeSite.key, legacy: legacy, room: room, token: sessionToken,
      started: startTime, recorder: recorder, slots: slots.filter { active.contains($0.key) }))
  }
  func receive(_ data: Data) -> Data {
    guard let event = try? JSONDecoder().decode(BrowserEvent.self, from: data), let owner else {
      return Data("{}".utf8)
    }
    // Reject a previous site's tab until Chrome has loaded the current allowlist.
    let telemost = telemostAvailable && event.site == JitsiSite.telemost.key
    let compatible = legacy ? event.version == "1.0.0" && event.site == nil :
      telemost || (!site.host.isEmpty && event.site == site.key)
    guard compatible else {
      if !reloadNeeded { reloadNeeded = true }
      return
        (try? JSONSerialization.data(withJSONObject: [
          "n": event.n, "state": "offline", "status": "Перезагрузите VoXcribe Connect в Chrome.",
        ])) ?? Data()
    }
    lastContact = uptime
    let olderVersion = installedVersion.map { event.version?.compare($0, options: .numeric) == .orderedAscending } ?? false
    let stale = olderVersion || (telemostAvailable && event.telemostEnabled != true)
    if let v = event.version {
      if version != v {
        if !stale { showHelp = false }
        version = v
        message = ""
      }
      if reloadNeeded != stale { reloadNeeded = stale }
      if !stale || event.canReload == true {
        // If Chrome keeps reporting the old version, show the manual recovery step.
        let pending = olderVersion && (room != nil || lastReloadRequest.map { uptime - $0 < 8 } ?? true)
        if automaticReload != pending { automaticReload = pending }
      }
    }
    do {
      let sameRoom = telemost == isTelemost && (event.meeting == room ||
        (event.meeting == nil && ["1.0.0", "1.1.0"].contains(event.version ?? "")))
      switch event.type {
      case "room": try update(event, telemost: telemost)
      case "pcm": transport.audio.consume([event])
      case "issue": if sameRoom { issue = "Не удалось прочитать дорожки встречи." }
      case "end":
        if sameRoom, let id = event.meeting, id == room {
          if recording { owner.finish() }
          clearMeeting()
        }
      case "show": showMain?()
      case "streams":
        if connected {
          showStreams()
          showMain?()
        }
      case "start": if sameRoom { start() }
      case "stop": if recording && sameRoom { owner.primaryAction() }
      case "pause":
        if recording && sameRoom { owner.perform(owner.recordingCommand) }
      default: break
      }
    } catch {
      warn(error.localizedDescription)
      if recording && owner.phase == .recording { owner.pause() }
    }
    var reply: [String: Any] = ["n": event.n]
    if event.type != "pcm" {
      let state =
        recording ? (owner.phase == .paused ? "paused" : "recording") : canStart ? "ready" : "idle"
      // Only an idle worker probe can request a reload. A room heartbeat, popup
      // action, disconnect grace period or paused recording must never trigger one.
      if olderVersion, event.type == "status", event.canReload == true, event.meeting == nil,
        room == nil, !recording, owner.phase == .idle,
        lastReloadRequest.map({ uptime - $0 > 30 }) ?? true {
        if !automaticReload { automaticReload = true }
        reply["reloadVersion"] = installedVersion
        lastReloadRequest = uptime
      }
      reply["batches"] = true
      reply["state"] = state
      reply["status"] = recording ? owner.status : status
      reply["seconds"] = Int(owner.elapsed)
      reply["armed"] = telemost ? monitorsTelemost : monitorsJitsi
      reply["canStart"] = canStart
      reply["title"] = connected ? recordingTitle : ""
      reply["meeting"] = connected
      reply["count"] = count
      reply["own"] = options.own
      reply["backup"] = recording ? backupLive : backup
      if recording, connected, let video = transport.video {
        reply["video"] = video.message
        if event.type == "room", event.meeting == room {
          let snapshot = video.snapshot()
          reply["tabStream"] = snapshot.tabStream
          reply["tabSize"] = snapshot.tabSize
        }
      }
      if telemost == isTelemost && event.meeting == room && acceptsMeetings && recording && connected { reply["token"] = sessionToken }
    }
    return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
  }
}
