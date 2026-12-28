import AVFoundation
import CoreAudio
import SwiftUI
import UniformTypeIdentifiers

enum Phase { case idle, preparing, recording, paused, saving, ready, running, complete }

@Observable final class RecordingMeters {
  var waveforms = SourceWaveforms()
  private(set) var waitingForSystemAudio = false
  @ObservationIgnored private var lastSystemSignal: Double = 0

  func updateSystemAudio(rms: Float, enabledAt: Double, now: Double) {
    // An idle output may deliver zeroes or no buffers at all. Keep the tap open in both cases.
    if rms > 0 { lastSystemSignal = now }
    waitingForSystemAudio = now - max(enabledAt, lastSystemSignal) >= 5
  }

  func clearSystemWarning() {
    waitingForSystemAudio = false
    lastSystemSignal = 0
  }
}

@MainActor final class Session: ObservableObject {
  let conference = Conference()
  let live = LiveTranscript()
  @Published var liveWidget = LiveWidgetMode.closed
  let updates = GitHubUpdates()
  var meetingRecording: Bool { conference.recording }
  var recorder: Recorder? { session }
  enum AutoStop { case speech, meeting }
  @Published private(set) var pendingAutoStop: AutoStop?
  // A manually started file keeps its original sources until the user chooses to switch.
  var meetingContext: Bool { meetingRecording || (conference.room != nil && phase == .idle) }
  @Published private(set) var speechSuspended = false
  var canRecord: Bool {
    guard pendingAutoStop == nil else { return false }
    if meetingRecording { return true }
    return (conference.room == nil || (phase == .paused && !automatic)) && sources.contains(true)
  }
  private(set) var settingsEdits: LanguageEdits?
  @Published var showingSettings = false {
    willSet {
      if newValue != showingSettings { settingsEdits = newValue ? LanguageEdits() : nil }
    }
  }
  func closeSettings() {
    guard settingsEdits?.confirmDiscard() != false else { return }
    showingSettings = false
  }
  // Retain the previous choice of a detached recorder on the first launch after upgrading.
  @Published var recorderWidgetEnabled = (UserDefaults.standard.object(forKey: "recorderWidgetEnabled") as? Bool)
    ?? (UserDefaults.standard.string(forKey: "recorderPlacement") == "window") {
    didSet { UserDefaults.standard.set(recorderWidgetEnabled, forKey: "recorderWidgetEnabled") }
  }
  // Both surfaces inherit the old setting until the user changes each one.
  private static func savedCompact(_ key: String) -> Bool {
    let defaults = UserDefaults.standard
    return (defaults.object(forKey: key) as? Bool) ?? defaults.bool(forKey: "recorderCompact")
  }
  @Published var recorderSidebarCompact = Session.savedCompact("recorderSidebarCompact") {
    didSet { UserDefaults.standard.set(recorderSidebarCompact, forKey: "recorderSidebarCompact") }
  }
  @Published var recorderWidgetCompact = Session.savedCompact("recorderWidgetCompact") {
    didSet { UserDefaults.standard.set(recorderWidgetCompact, forKey: "recorderWidgetCompact") }
  }
  @Published var hideLibrary = false
  @Published var dropping = false
  private(set) var processing: ProcessingTime?
  private(set) var autoProcessing: ProcessingTime?
  @Published var phase = Phase.idle {
    didSet {
      processing = busy ? ProcessingTime() : nil
      if phase != .recording { meters.clearSystemWarning() }
      if (phase == .saving || phase == .idle) && recordings.showingLive {
        transcription.backToList()
      }
    }
  }
  @Published var elapsed = 0.0
  let meters = RecordingMeters()
  @Published var sources = [true, true]
  @Published private(set) var routes = [AudioRoute]()
  private var deviceMonitor: DeviceMonitor?
  private var deviceRefresh: Task<Void, Never>?
  @Published var problem: String?
  @Published var recovery: URL?
  @Published var asking = false
  var showRecordings: (() -> Void)?
  let transcription: Transcription
  var changeIcon: (() -> Void)?
  let recordingFolder = RecordingFolder()
  let appFilter = AppFilter()
  let recordings: Recordings
  // Segmented files keep their own clock, source filter and save path even in manual mode.
  @Published private var segmented = false
  @Published private(set) var manualContinuation = false
  var automatic: Bool { segmented && !manualContinuation }
  @Published private(set) var waiting = false {
    didSet { if waiting && recordings.showingLive { transcription.backToList() } }
  }
  var hasActiveRecording: Bool {
    !waiting && (capturing || (phase == .preparing && session != nil))
  }
  var liveTitle: String {
    meetingContext ? conference.recordingTitle : automatic ? "Автозапись" : "Текущая запись"
  }
  var liveStatus: String {
    if phase == .paused { return "На паузе" }
    if meetingRecording && !conference.lost { return "Идёт запись" }
    return status
  }
  var mayPreviewTracks: Bool {
    !showingSettings && transcription.setup == nil && !recordings.search && !recordings.multi
      && (!transcription.showing
        || (transcription.phase == .preparing && recordings.current?.done == true
          && transcription.displayedURL == recordings.current?.id)
        || (transcription.phase == .complete && transcription.chat
          && !transcription.modified && !transcription.locked))
      && recordings.movieEditor == nil && recordings.playing == nil && recordings.editing?.playing != true
      && recordings.editing?.selection == nil && recordings.editing?.splitPlan == nil
      && recordings.editing?.history.isEmpty != false
  }
  @Published private(set) var noiseDB: Int?
  @Published private(set) var checkingSpeech = false
  @Published private(set) var rejected = 0
  @Published private(set) var silence = 0
  @Published private(set) var pendingSaves = 0
  private var saveError = false
  private var endingAuto = false
  private var quitWhenFinished = false
  var timeout: Int { AutoSegments.durationSetting }
  var autoLabel: String {
    if waiting {
      return checkingSpeech ? "Проверка речи" : "Ожидание речи"
    }
    if silence >= 2 {
      return "До завершения " + String(max(0, timeout - silence))
        + " с"
    }
    return "Идёт запись"
  }
  private var session: Recorder?
  @Published private(set) var screenPlan: ScreenPlan?
  @Published private(set) var screenAudioApp: String?
  @Published private(set) var screenCountdown = 0
  private var displayCapture: DisplayCapture?
  private var screenExports = [String: DisplayCapture]()
  var screenFormat: ScreenQuality? { displayCapture?.quality }
  var allowsScreen: Bool { !segmented && !meetingContext && !busy && !asking && pendingAutoStop == nil }
  func cancelCountdown() { screenCountdown = 0 }

  var displayCaptureSize: CGSize? { displayCapture?.size }

  func configureScreen(_ plan: ScreenPlan, mic: Bool, sound: Bool, start: Bool) {
    guard allowsScreen, mic || sound else { return }
    guard phase == .recording else {
      if sources[0] != mic { toggle(0) }
      if sources[1] != sound { toggle(1) }
      setScreen(plan)
      if start && phase == .idle { perform(.start) }
      return
    }
    asking = true
    Task {
      defer { asking = false }
      do {
        if mic && !sources[0] { try await microphone() }
        guard phase == .recording, !meetingRecording, !segmented, let session else { return }
        if mic && !sources[0] { try enable(0); sources[0] = true }
        // Disconnect the previous scope before changing sources. Never silently widen it on failure.
        if sources[1] && (!sound || screenAudioApp != plan.soundApp) {
          session.disable(1)
          meters.waveforms.clear(1)
          sources[1] = false
        }
        let oldScope = screenAudioApp
        screenAudioApp = plan.soundApp
        if sound && !sources[1] {
          do { try enable(1); sources[1] = true }
          catch { screenAudioApp = oldScope; throw error }
        }
        if !mic && sources[0] { toggle(0) }
        asking = false
        setScreen(plan)
      } catch {
        if !sources.contains(true) && phase == .recording { pause() }
        problem = error.localizedDescription
      }
    }
  }

  func setScreen(_ plan: ScreenPlan?) {
    guard allowsScreen else { return }
    if let session { displayCapture?.stop(at: session.seconds) }
    screenPlan = plan
    // Turning off the picture must never expand an app-only tap to all system audio.
    if plan == nil && capturing { return }
    let previous = screenAudioApp
    screenAudioApp = plan?.soundApp
    if previous != screenAudioApp && sources[1] { reconnect(1) }
    if phase == .recording { startScreen() }
  }

  private func startScreen() {
    guard let session, let screenPlan, !segmented, !meetingRecording else { return }
    let capture = displayCapture ?? DisplayCapture(folder: session.folder)
    displayCapture = capture
    capture.onFailure = { [weak self, weak capture] reason in
      guard let self, self.displayCapture === capture, let rec = self.session else { return }
      capture?.stop(at: rec.seconds)
      self.screenPlan = nil
      self.problem = reason + " Запись звука продолжается."
    }
    do { try capture.start(screenPlan, recorder: session) }
    catch { capture.onFailure?(error.localizedDescription) }
  }

  private var timer: Timer?
  private var enabledAt = [0.0, 0.0]
  private var quitAfterSave = false
  @Published private(set) var exports = [AudioExportJob]() {
    didSet { AudioExportJob.store(exports) }
  }
  @Published private(set) var exportPercent = 0
  private(set) var exportClock: ProcessingTime?
  var windowVisible: () -> Bool = { true }
  private var interval = 0.0
  private var nextSpaceCheck = 0.0
  var capturing: Bool { phase == .recording || phase == .paused }
  var busy: Bool { phase == .preparing || phase == .saving }
  var status: String {
    switch phase {
    case .idle where meetingContext:
      return conference.connected ? "В комнате · " + conference.recordingTitle : "Восстановление связи"
    case .idle: return sources.contains(true) ? "Готово к записи" : "Включите источник звука"
    case .preparing: return screenCountdown > 0 ? "Запись через \(screenCountdown)…" : "Подготовка…"
    case .recording where meetingRecording:
      return conference.lost
        ? (conference.backupLive ? "Пишется только резерв" : "Связь прервана")
        : "Запись · " + conference.site.title
    case .recording: return automatic ? autoLabel : (screenPlan == nil ? "Идёт запись" : "Запись экрана")
    case .paused: return "Запись приостановлена"
    case .saving: return "Сохраняем запись…"
    case .ready: return "Готово к транскрибации"
    case .running: return "Распознаём речь"
    case .complete: return "Текст готов"
    }
  }
  init() {
    let files = Recordings()
    recordings = files
    transcription = Transcription(files: files)
    deviceMonitor = DeviceMonitor { [weak self] in
      // Core Audio may announce the device list and both defaults in separate callbacks.
      self?.deviceRefresh?.cancel()
      self?.deviceRefresh = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        self?.refresh()
      }
    }
    refresh()
    exports = AudioExportJob.restore()
    findRecovery()
    conference.bind(self)
    startExport()
  }
  func findRecovery() {
    guard !capturing, pendingSaves == 0 else { return }
    recovery =
      (try? FileManager.default.contentsOfDirectory(
        at: Recorder.recovery, includingPropertiesForKeys: nil))?.first { dir in
        !exports.contains(where: { $0.id == dir.lastPathComponent }) &&
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
          $0.hasSuffix(".pcm")
        }.contains {
          ((try? dir.appendingPathComponent($0).resourceValues(forKeys: [.fileSizeKey]).fileSize)
            ?? 0) > 0
        }
      }
  }
  private func source(_ index: Int) -> AudioRoute.Source {
    index == 0 ? .microphone : (meetingContext ? .meetingOutput : .output)
  }
  func refresh() {
    let next = (0...1).map { AudioRoute(source($0), devices: Device.list(input: $0 == 0)) }
    guard routes != next else { return }
    let previous = routes
    routes = next
    for i in next.indices {
      if phase == .idle && next[i].devices.isEmpty && !meetingContext { sources[i] = false }
      guard !previous.isEmpty else { continue }
      let old = previous[i].selected
      let new = next[i].selected
      // A change of label or switching between System and the same device needs no restart.
      if old?.id != new?.id || old?.uid != new?.uid { reconnect(i) }
    }
  }
  func microphone() async throws {
    if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
      let ok = await AVCaptureDevice.requestAccess(for: .audio)
      guard ok else {
        throw Failure(
          "Разрешите микрофон в настройках конфиденциальности macOS или отключите его в виджете.")
      }
    }
  }
  func enable(_ i: Int) throws {
    guard let d = routes[i].selected else {
      throw Failure("\(routes[i].title). Подключите устройство или выберите другой источник звука.")
    }
    try session?.enable(i, device: d, apps: i == 1 ? (segmented ? appFilter.ids : screenAudioApp.map { [$0] }) : nil)
    enabledAt[i] = ProcessInfo.processInfo.systemUptime
  }
  func toggle(_ i: Int) {
    if sources[i] {
      removeSpeechTrigger(i)
      session?.disable(i)
      meters.waveforms.clear(i)
      if i == 1 { meters.clearSystemWarning() }
      sources[i] = false
      if !sources.contains(true) && phase == .recording { pause() }
    } else if segmented && i == 1 && appFilter.ids?.isEmpty == true {
      problem = "Выберите приложения в настройках автозаписи."
    } else if phase == .recording {
      asking = true
      Task {
        defer { asking = false }
        do {
          if i == 0 { try await microphone() }
          guard phase == .recording, !meetingRecording else { return }
          try enable(i)
          sources[i] = true
        } catch { problem = error.localizedDescription }
      }
    } else {
      sources[i] = true
    }
  }
  func changeDevice(_ index: Int, _ device: Device?) {
    guard !meetingRecording, !(meetingContext && index == 0) else { return }
    AudioRoute.save(device, for: source(index))
    refresh()
  }
  private func reconnect(_ index: Int) {
    if meetingContext && (index == 0 || !conference.backup) { return }
    meters.waveforms.clear(index)
    if index == 1 { meters.clearSystemWarning() }
    guard phase == .recording else { return }
    if meetingRecording {
      guard index == 1, conference.backup else { return }
      session?.disable(index)
      enableBackup()
      return
    }
    guard sources[index] else { return }
    session?.disable(index)
    do { try enable(index) } catch {
      sourceFailed(index, message: error.localizedDescription)
    }
  }
  private func sourceFailed(_ index: Int, message: String) {
    // Losing a device must not turn an automatic clip into an unbounded manual recording.
    if automatic && speechTriggers == [index] {
      finish()
      sources[index] = false
      meters.waveforms.clear(index)
    } else {
      toggle(index)
    }
    problem = message
  }
  private func enableBackup() {
    let message = "Резерв недоступен. "
    do {
      try enable(1)
      conference.backupLive = true
      if conference.warning.hasPrefix(message) { conference.warning = "" }
    } catch {
      conference.backupLive = false
      conference.warn(message + error.localizedDescription)
    }
  }
  func savePanel(name: String, type: UTType, folder: URL? = nil) -> URL? {
    let p = NSSavePanel()
    p.nameFieldStringValue = name
    p.allowedContentTypes = [type]
    p.directoryURL =
      folder ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
    p.canCreateDirectories = true
    p.level = .modalPanel
    NSApp.activate(ignoringOtherApps: true)
    return p.runModal() == .OK ? p.url : nil
  }
  var autoEnabled: Bool { meetingContext ? conference.options.automatic : automatic }

  var speechEnabled: Bool { automatic || speechSuspended }
  @Published private var speechTriggers = Set<Int>()
  func speechTrigger(_ index: Int) -> Bool {
    speechEnabled && speechTriggers.contains(index)
  }
  func setSpeechTrigger(_ index: Int, enabled: Bool) {
    guard canToggleSpeech, sources[index], enabled != speechTrigger(index) else { return }
    var next = speechEnabled ? speechTriggers : []
    if enabled { next.insert(index) } else { next.remove(index) }
    updateSpeechTriggers(next)
  }

  private func removeSpeechTrigger(_ index: Int) {
    guard speechTrigger(index) else { return }
    updateSpeechTriggers(speechTriggers.subtracting([index]))
  }

  private func updateSpeechTriggers(_ next: Set<Int>) {
    let enabled = !next.isEmpty
    if enabled && phase != .idle && !speechEnabled && !validateSpeechSettings() { return }
    speechTriggers = next
    if enabled && speechEnabled {
      if automatic { session?.setSpeechTriggers(next) }
      return
    }
    if speechSuspended || (capturing && !segmented) {
      // A manual file keeps recording until Stop, then the selected triggers take over.
      speechSuspended = enabled
    } else if enabled && phase == .idle {
      record(auto: true)
    } else if segmented && capturing && enabled != automatic, let session {
      if enabled { session.setSpeechTriggers(next) }
      // The detector may already have opened a file since the last UI tick.
      if session.setSpeechDetection(enabled) {
        manualContinuation = !enabled
        meters.clearSystemWarning()
        waiting = false
        silence = 0
        checkingSpeech = false
        changeIcon?()
      } else {
        finish()
      }
    }
  }
  var canToggleSpeech: Bool {
    !busy && !asking && pendingAutoStop == nil && conference.room == nil && screenPlan == nil
      && (speechEnabled || manualContinuation || sources.contains(true))
  }

  var meetingOffer: String? {
    guard capturing, !automatic, !meetingRecording, !asking, pendingAutoStop == nil,
      conference.connected, conference.options.available, conference.options.automatic,
      !conference.skipAutoStart else { return nil }
    return conference.room
  }

  func resolveMeetingOffer(room: String, switchToMeeting: Bool) {
    guard meetingOffer == room else { return }
    if switchToMeeting {
      // Closing the file is synchronous. Its export can continue alongside the meeting.
      finish()
      if !conference.skipAutoStart { conference.start() }
    } else {
      conference.keepOrdinaryRecording()
    }
  }

  func roomChanged() {
    if conference.room != nil {
      if phase == .idle { screenPlan = nil; screenAudioApp = nil }
      if automatic && capturing {
        speechSuspended = phase == .recording || pendingAutoStop == .speech
        finish()
      }
      refresh()
    } else {
      refresh()
      restoreSpeechIfNeeded()
    }
    changeIcon?()
    objectWillChange.send()
  }

  private func restoreSpeechIfNeeded() {
    guard speechSuspended, conference.room == nil, phase == .idle, pendingAutoStop == nil else { return }
    speechSuspended = false
    if !saveError && !quitAfterSave && !quitWhenFinished { record(auto: true) }
  }
  enum RecordingCommand: Int {
    case start, startMeeting, recordNow, pause, resume, stop
    var title: String {
      switch self {
      case .start: return "Начать запись"
      case .startMeeting: return "Записать встречу"
      case .recordNow: return "Записать сейчас"
      case .pause: return "Пауза"
      case .resume: return "Продолжить запись"
      case .stop: return "Стоп"
      }
    }
    var symbol: String {
      switch self {
      case .start, .startMeeting, .recordNow: return "record.circle"
      case .pause: return "pause.fill"
      case .resume: return "play.fill"
      case .stop: return "stop.fill"
      }
    }
  }

  var recordingCommand: RecordingCommand {
    switch phase {
    case .recording: return .pause
    case .paused: return .resume
    default: return meetingContext ? .startMeeting : .start
    }
  }

  func allows(_ command: RecordingCommand) -> Bool {
    guard !busy, !asking, pendingAutoStop == nil else { return false }
    switch command {
    case .start: return phase == .idle && canRecord
    case .startMeeting: return conference.canStart
    case .recordNow: return phase == .recording && waiting && automatic && canRecord
    case .pause: return phase == .recording
    case .resume: return phase == .paused && canRecord
    case .stop: return capturing && !waiting
    }
  }

  func perform(_ command: RecordingCommand) {
    // The recording may have finished automatically while the menu was open.
    guard allows(command) else { return }
    switch command {
    case .start, .resume: record()
    case .startMeeting: conference.start()
    case .recordNow:
      do {
        guard let session else { return }
        try session.startManualSegment()
        manualContinuation = true
        speechSuspended = true
        waiting = false
        checkingSpeech = false
        silence = 0
        changeIcon?()
      } catch { problem = error.localizedDescription }
    case .pause: pause()
    case .stop: primaryAction()
    }
  }

  func primaryAction() {
    guard !busy, !asking, pendingAutoStop == nil, !waiting else { return }
    guard capturing else {
      record()
      return
    }
    guard autoEnabled else {
      // Stopping the ordinary recording is not consent to switch to the open meeting.
      if meetingOffer != nil { conference.keepOrdinaryRecording() }
      finish()
      return
    }

    // Close the current file immediately. Neither trigger can restart while the sheet is open.
    if automatic {
      pause()
      guard stopSegment() else { return }
      pendingAutoStop = .speech
    } else {
      pendingAutoStop = .meeting
      finish()
    }
  }

  func resolveAutoStop(disable: Bool) {
    guard let mode = pendingAutoStop else { return }
    pendingAutoStop = nil
    if mode == .meeting {
      if disable { conference.setAuto(false) }
    } else if disable {
      speechSuspended = false
      if automatic && capturing { finish() }
    } else if automatic && phase == .paused && !saveError && conference.room == nil {
      record()
    }
    restoreSpeechIfNeeded()
  }
  private func validateSpeechSettings() -> Bool {
    transcription.refreshModels()
    guard transcription.autoReady else {
      UserDefaults.standard.set(2, forKey: "settingsPage")
      showingSettings = true
      problem =
        "Для автозаписи нужны GigaAM-v4 и Silero VAD. Загрузите обе модели и дождитесь окончания установки."
      return false
    }
    if sources[1] && appFilter.ids?.isEmpty == true {
      problem = "Выберите приложения в настройках автозаписи или отключите системный звук."
      return false
    }
    return true
  }

  private func setAutomatic(_ value: Bool) {
    segmented = value
    manualContinuation = false
    transcription.autoModelsBusy = value
    appFilter.locked = value
    waiting = value
    silence = 0
    checkingSpeech = false
    noiseDB = nil
    if value { rejected = 0 }
  }
  func record(auto: Bool = false, meeting: Bool = false) {
    guard phase == .idle || phase == .paused, meeting ? conference.canStart : canRecord else { return }
    refresh()
    if meeting || meetingRecording {
      do {
        if phase == .idle {
          let rec = try Recorder(destination: recordingFolder.url)
          session = rec
          try conference.begin(rec)
          startLive(rec.folder, meeting: true)
        }
        guard let rec = session else { return }
        rec.resume()
        if conference.backup { enableBackup() }
        conference.resume()
        phase = .recording
        changeIcon?()
        scheduleMeter()
      } catch {
        if let rec = session { try? rec.close() }
        conference.ended(preventRetry: true)
        session = nil
        phase = .idle
        problem = error.localizedDescription
      }
      return
    }
    let continuing = phase == .paused
    if !continuing {
      if auto {
        speechTriggers = speechTriggers.filter { sources[$0] }
        guard !speechTriggers.isEmpty, validateSpeechSettings() else { return }
      }
      setAutomatic(auto)
      saveError = false
    }
    let destination = recordingFolder.url
    phase = .preparing
    Task { [self] in
      do {
        if sources[0] { try await microphone() }
        if !continuing && !auto && screenPlan != nil {
          for n in (1...3).reversed() {
            screenCountdown = n
            try await Task.sleep(for: .seconds(1))
            guard screenCountdown != 0 else { phase = .idle; return }
          }
          screenCountdown = 0
          guard conference.room == nil else {
            screenPlan = nil
            screenAudioApp = nil
            throw Failure("Во время отсчёта началась встреча. Выберите источник записи ещё раз.")
          }
        }
        if automatic && conference.room != nil {
          if continuing {
            phase = .paused
            finish()
          } else {
            setAutomatic(false)
            reset()
          }
          speechSuspended = true
          return
        }
        if !continuing {
          session = try Recorder(destination: destination, automatic: automatic)
          if automatic { session?.setSpeechTriggers(speechTriggers) }
        }
        session?.resume()
        for i in 0...1 where sources[i] { try enable(i) }
        phase = .recording
        if !continuing && !segmented, let session { startLive(session.folder) }
        startScreen()
        changeIcon?()
        scheduleMeter()
      } catch {
        session?.pause()
        if !continuing {
          if let rec = session {
            try? rec.close()
            try? FileManager.default.removeItem(at: rec.folder)
          }
          session = nil
          setAutomatic(false)
          findRecovery()
        }
        phase = continuing ? .paused : .idle
        problem = error.localizedDescription
      }
    }
  }
  private func scheduleMeter() {
    timer?.invalidate()
    interval = !windowVisible() ? 0.5 : waiting ? 0.2 : 0.05
    let tick = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.meter() }
    }
    tick.tolerance = interval * 0.15
    timer = tick
    RunLoop.main.add(tick, forMode: .common)
  }
  private func updateClock(_ value: Double) {
    if Int(elapsed) != Int(value) { elapsed = value }
  }
  func meter() {
    guard phase == .recording, let rec = session else { return }
    let visible = windowVisible()
    let now = ProcessInfo.processInfo.systemUptime
    if now >= nextSpaceCheck {
      nextSpaceCheck = now + 15
      do { try Export.checkSpace(Recorder.recovery, bytes: 0) }
      catch { pause(); problem = error.localizedDescription; return }
    }
    if interval != (!visible ? 0.5 : waiting ? 0.2 : 0.05) { scheduleMeter() }
    if segmented {
      let status = rec.automaticStatus(directory: recordingFolder.url)
      updateClock(status.duration ?? 0)
      if noiseDB != status.noiseDB { noiseDB = status.noiseDB }
      if checkingSpeech != status.checking { checkingSpeech = status.checking }
      if automatic && silence != status.silence && status.duration != nil { silence = status.silence }
      if waiting != (status.duration == nil) {
        waiting = status.duration == nil
        changeIcon?()
      }
      saveClips(status.finished)
      if let folder = status.folder {
        if live.folder != folder { startLive(folder, automatic: automatic) }
        live.tick(status.duration ?? 0)
      }
    } else {
      updateClock(rec.seconds)
      live.tick(rec.seconds, names: meetingRecording ? conference.labels : nil)
    }
    let (rms, err) = rec.levels()
    if visible { meters.waveforms.append(meetingRecording ? [conference.selfLevel, rms[1]] : rms) }
    if let err {
      pause()
      problem = err
      return
    }
    if meetingRecording {
      let stalled = "Резерв не получает звук. Проверьте выход и разрешение macOS."
      if conference.backupLive && rec.stalled(1, since: enabledAt[1]) {
        conference.warn(stalled)
      } else if conference.warning == stalled {
        conference.warning = ""
      }
      return
    }
    if sources[1] && !automatic {
      meters.updateSystemAudio(rms: rms[1], enabledAt: enabledAt[1], now: now)
    }
    if sources[0] && rec.stalled(0, since: enabledAt[0]) {
      sourceFailed(0, message: "Микрофон не передаёт данные. Проверьте доступ и устройство.")
    }
  }
  func pause() {
    if let session { displayCapture?.stop(at: session.seconds) }
    if meetingRecording { conference.suspend() }
    timer?.invalidate()
    timer = nil
    session?.pause()
    if !segmented { elapsed = session?.seconds ?? elapsed }
    live.pause(elapsed, names: meetingRecording ? conference.labels : nil)
    phase = .paused
    changeIcon?()
  }
  private func saveClips(_ clips: [AudioClip]) {
    for clip in clips {
      if live.folder == clip.folder {
        live.end(clip.folder, seconds: .infinity)
        liveWidget = .closed
      }
      if pendingSaves == 0 { autoProcessing = ProcessingTime() }
      pendingSaves += 1
      Task {
        do {
          if let file = try await clip.save(keepSource: true) {
            recordings.add(file, select: false)
            await attachLive(clip.folder, to: file)
          } else {
            live.discard(clip.folder)
            rejected += 1
          }
        } catch {
          saveError = true
          if automatic && phase == .recording { pause() }
          problem =
            error.localizedDescription
            + "\nИсходный звук оставлен для восстановления. Выключите автозапись и выберите «Восстановить незавершённую запись»."
        }
        pendingSaves -= 1
        if pendingSaves == 0 { autoProcessing = nil }
        finishAutoIfReady()
      }
    }
  }
  private func finishAutoIfReady() {
    guard endingAuto && pendingSaves == 0 else { return }
    endingAuto = false
    setAutomatic(false)
    reset()
    findRecovery()
    if quitWhenFinished && !saveError { transcription.exitAfterSaving() }
    restoreSpeechIfNeeded()
  }
  func finish(quit: Bool = false) {
    guard let rec = session else { return }
    pause()
    var closeFailed = false
    do { try rec.close() } catch {
      closeFailed = true
      saveError = true
      problem = error.localizedDescription
    }
    if closeFailed && meetingOffer != nil { conference.keepOrdinaryRecording() }
    if meetingRecording {
      do { try conference.saveJournal(rec) }
      catch { problem = "Не удалось сохранить метаданные встречи. " + error.localizedDescription }
    }
    let hadVideo = displayCapture != nil
    if let displayCapture { screenExports[rec.folder.lastPathComponent] = displayCapture }
    displayCapture = nil
    screenPlan = nil
    screenAudioApp = nil
    session = nil
    if segmented {
      phase = .saving
      // The previous speech clips can finish validating while Jitsi records a new file.
      if conference.room != nil && !quit {
        saveClips(rec.automaticStatus(directory: recordingFolder.url).finished)
        setAutomatic(false)
        reset()
        return
      }
      endingAuto = true
      quitWhenFinished = quit
      changeIcon?()
      saveClips(rec.automaticStatus(directory: recordingFolder.url).finished)
      finishAutoIfReady()
      return
    }
    live.end(rec.folder)
    liveWidget = .closed
    let meeting = meetingRecording
    if meeting { conference.ended(preventRetry: quit || closeFailed) }
    if closeFailed {
      speechSuspended = false
      reset()
      recovery = rec.folder
      problem = (problem ?? "Ошибка записи.") + "\nИсходники сохранены для восстановления."
      return
    }
    quitAfterSave = quit
    reset()
    if quit { phase = .saving }
    export(
      rec.folder,
      .automatic(
        rec.startedAt, directory: rec.destination,
        prefix: meeting ? conference.recordingTitle : (hadVideo ? "Запись экрана" : "Запись")))
    restoreSpeechIfNeeded()
  }
  func recover() {
    guard let folder = recovery,
      let path = savePanel(name: "Восстановленная запись.m4a", type: .mpeg4Audio)
    else { return }
    export(folder, .chosen(path))
  }
  func export(_ folder: URL, _ destination: Export.Destination) {
    guard let job = AudioExportJob(folder: folder, destination: destination),
      !exports.contains(where: { $0.id == job.id }) else { return }
    if recovery?.lastPathComponent == job.id { recovery = nil }
    exports.append(job)
    if exports.count == 1 { startExport() }
  }
  private func startExport() {
    guard let job = exports.first else {
      exportClock = nil
      if quitAfterSave {
        quitAfterSave = false
        reset()
        transcription.exitAfterSaving()
      }
      return
    }
    exportClock = ProcessingTime()
    exportPercent = 0
    Task { [self] in
      do {
        let videoOK = await conference.finalizeVideo(in: job.folder)
        let screenOK = try await screenExports.removeValue(forKey: job.id)?.waitForFiles() ?? true
        let file = try await Export(folder: job.folder, destination: job.destination).save { [weak self] value in
          Task { @MainActor in
            if self?.exports.first?.id == job.id { self?.exportPercent = value }
          }
        }
        let follow = phase == .idle && exports.count == 1 && !recordings.multi && !recordings.search
          && !showingSettings && !transcription.showing && recordings.movieEditor == nil
          && transcription.launch == nil && transcription.activeReview == nil && transcription.reply == nil
          && recordings.editing == nil && recordings.playing == nil
        let videos = (try? Export.videoFiles(in: job.folder)) ?? []
        if FileManager.default.fileExists(atPath: job.folder.appendingPathComponent(Export.screenFile).path) {
          var ready: URL?
          do { ready = try await ScreenMovie.publish(file) }
          catch { problem = "Исходники сохранены. Соберите MP4 в монтаже. " + error.localizedDescription }
          recordings.noteMeeting(for: file, videos: videos, ready: ready)
        } else if FileManager.default.fileExists(atPath: job.folder.appendingPathComponent(Export.journalFile).path) {
          recordings.noteMeeting(for: file, videos: videos)
        }
        if !videoOK || !screenOK {
          problem = "Аудиозапись сохранена. Часть видео не удалось записать. Проверьте файлы рядом с аудио."
        }
        recordings.add(file, select: follow)
        await attachLive(job.folder, to: file)
        if follow && !transcription.locked { showRecordings?() }
      } catch {
        if quitAfterSave { quitAfterSave = false; reset() }
        recovery = job.folder
        problem = error.localizedDescription + "\nИсходники сохранены. Используйте «Восстановить незавершённую запись»."
      }
      exports.removeFirst()
      findRecovery()
      startExport()
    }
  }
  func reset() {
    phase = .idle
    elapsed = 0
    meters.waveforms = SourceWaveforms()
    refresh()
    changeIcon?()
  }
  private func stopSegment() -> Bool {
    guard automatic, !waiting, let session else { return false }
    do {
      let batch = try session.endSegment()
      saveClips(batch)
      elapsed = 0
      waiting = true
      silence = 0
      changeIcon?()
      return true
    } catch {
      problem = error.localizedDescription
      return false
    }
  }
}
