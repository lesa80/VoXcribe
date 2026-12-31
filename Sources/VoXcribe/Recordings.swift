import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

func durationText(_ d: Double) -> String {
  guard d > 0 else { return "—" }
  return d >= 3600 ? clockText(d) : String(clockText(d).suffix(5))
}
struct Clip: Identifiable {
  let id: URL
  var projectID: UUID?
  var projectTitle: String?
  var originalName: String?
  var name: String { projectTitle ?? id.deletingPathExtension().lastPathComponent }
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
    if projectID != nil { return "Начало " + Self.displayTime.string(from: date) }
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
    return date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "ru_RU")))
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

  // Store only explicit choices. A replacement file at the same path starts shared.
  @Published private var personalMicrophones: [String: [String: UInt64]] {
    didSet { defaults.set(personalMicrophones, forKey: "personalMicrophones") }
  }

  func isOwnReply(track: Int?, in media: Media) -> Bool {
    switch media.chatRole(for: track) {
    case .localParticipant: return true
    case .other: return false
    case .microphone:
      guard let track, let number = media.fileNumber else { return false }
      if let project = projects[media.url] { return project.info.personal.contains(track) }
      return personalMicrophones[media.url.standardizedFileURL.path]?[String(track)] == number
    }
  }

  func setPersonalMicrophone(_ personal: Bool, track: Int, in media: Media) {
    guard media.chatRole(for: track) == .microphone, let number = media.fileNumber else { return }
    if projects[media.url] != nil {
      updateProject(media.url) { if personal { $0.personal.insert(track) } else { $0.personal.remove(track) } }
      return
    }
    let path = media.url.standardizedFileURL.path
    var choices = personalMicrophones[path] ?? [:]
    choices[String(track)] = personal ? number : nil
    personalMicrophones[path] = choices.isEmpty ? nil : choices
  }
  private(set) var projects = [URL: ProjectFolder]()
  private var index: RecordingIndex?
  private var metadata = [URL: RecordingIndex.Metadata]()
  private var pending = ArraySlice<URL>()
  private var loading = 0
  private var sectionsCache: RecordingSections?
  @Published private(set) var clips = [Clip]() { didSet { sectionsCache = nil } }
  var listing: RecordingSections {
    if let cache = sectionsCache, Calendar.current.isDateInToday(cache.created) { return cache }
    let list = query.isEmpty ? clips : clips.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.originalName?.localizedCaseInsensitiveContains(query) == true }
    let result = RecordingSections(list)
    sectionsCache = result
    return result
  }
  func refreshCalendar() {
    sectionsCache = nil
    objectWillChange.send()
  }
  private var newestID: URL? { clips.max { $0.date < $1.date }?.id }
  // Only saved files belong to selection, persistence and bulk actions.
  @Published var showingLive = false
  @Published var projectFocus = false
  @Published var projectLane: Int?
  @Published var originalPath: URL?
  @Published var projectSection: ProjectSection?
  private var browsing: [URL: (ProjectSection?, URL?, Int?)] = [:]
  func rememberVersion(_ path: URL) {
    originalPath = path
    if let file = selection.first, let project = projects[file], let id = project.versionID(path), project.info.current != id {
      updateProject(file) { $0.current = id }
    }
    if projectSection == nil { projectSection = .chat }
  }
  @Published var selection = [URL]() {
    didSet {
      if showingLive && !selection.isEmpty { showingLive = false }
      if selection.first != oldValue.first {
        if let old = oldValue.first {
          browsing[old] = (projectSection, originalPath, projectLane)
        }
        let saved = selection.first.flatMap { browsing[$0] }
        projectSection = saved?.0
        originalPath = saved?.1 ?? selection.first.flatMap { projects[$0] }.flatMap { $0.version($0.info.current) }
        projectLane = saved?.2
        projectFocus = false
        stopPlayback()
      }
    }
  }
  @Published var multi = false
  @Published var hover: URL?
  @Published var query = "" { didSet { sectionsCache = nil } }
  @Published var search = false
  func closeSearch() {
    query = ""
    search = false
  }
  @Published private(set) var processing: ProcessingTime?
  @Published var merging = false
  @Published var confirm = false
  @Published var cleanupAfterMerge: Bool {
    didSet { defaults.set(cleanupAfterMerge, forKey: "cleanupAfterMerge") }
  }
  @Published var problem: String?
  @Published var playing: URL?
  let playhead = TranscriptPlayhead()
  private var periodic: Any?
  private var seekGeneration = 0
  private var seeking = false
  private var player: AVPlayer?
  private var playbackStatus: NSKeyValueObservation?
  private var observer: NSObjectProtocol?
  private var errorObserver: NSObjectProtocol?
  let movieJob = MovieJob()
  @Published var videoFor: URL?
  @Published var movieEditor: MovieEditor?
  private var movieChoices = [URL: MoviePreset]()

  func checkVideo(_ file: URL?, count: Int? = nil) async {
    if let editor = movieEditor, editor.url == file { return }
    closeMovie()
    videoFor = nil
    guard let file else { return }
    let linked = texts[file.path]?.contains { $0.hasSuffix(".jitsi.mp4") || $0.hasSuffix(".screen.mp4") } == true
    if let count { videoFor = linked || count > 0 ? file : nil }
    else if linked { videoFor = file }
    else if await MovieProject.videoCount(file) > 0 && !Task.isCancelled { videoFor = file }
  }

  func showMovie(_ file: URL) {
    guard videoFor == file, editing?.saving != true else { return }
    hideAudio()
    let position = playhead.position(file)
    stopPlayback()
    let activeText = projects[file].flatMap { $0.version($0.info.current) } ?? transcript(file)
    let pinned = projects[file].flatMap { $0.version($0.info.pinned) } ?? (defaults.dictionary(forKey:"movieTranscriptVersions") as? [String:String])?[file.path]
      .map { URL(fileURLWithPath:$0) }
    let editor = MovieEditor(url: file, restoring: movieChoices[file], transcript: pinned ?? activeText,
      defaults: defaults)
    editor.playback.initialPosition = position
    editor.versions = versions(file)
    editor.chatVersion = activeText
    editor.pinnedText = pinned
    editor.pin = { [weak self] path in
      guard let self else { return }
      if let project = projects[file] {
        updateProject(file) { $0.pinned = project.versionID(path) }
        return
      }
      var map = defaults.dictionary(forKey:"movieTranscriptVersions") as? [String:String] ?? [:]
      map[file.path] = path?.path
      defaults.set(map,forKey:"movieTranscriptVersions")
    }
    editor.playback.beforePlay = { [weak self] in self?.stopPlayback() }
    editor.changed = { [weak self] choice in self?.movieChoices[file] = choice }
    movieEditor = editor
  }

  func closeMovie() {
    guard let movie = movieEditor else { return }
    movie.playback.pause()
    if current?.id == movie.url {
      playhead.move(to: movie.playback.initialPosition ?? movie.playback.seconds, url: movie.url)
    }
    movieEditor = nil
  }

  func hasAudioEdits(_ file: URL) -> Bool {
    guard let editor = editing?.clip.id == file ? editing : drafts[file] else { return false }
    return !editor.history.isEmpty || !editor.omitted.isEmpty || editor.includeMix != editor.audio?.meetingMix
  }
  @Published var exporting = false
  @Published var editing: EditSession?
  @Published var includeArtifacts: Bool {
    didSet { defaults.set(includeArtifacts, forKey: "includeArtifacts") }
  }
  private var drafts: [URL: EditSession] = [:]
  func hideAudio() {
    closeMovie()
    guard let editor = editing, !editor.saving else { return }
    editor.stop()
    if current?.id == editor.clip.id {
      playhead.move(to: editor.sourcePosition, url: editor.clip.id)
    }
    if hasAudioEdits(editor.clip.id) { drafts[editor.clip.id] = editor }
    editing = nil
  }

  func edit(_ clip: Clip) {
    closeMovie()
    guard editing?.saving != true, !deleting else { return }
    if editing?.clip.id == clip.id { return }
    hideAudio()
    let position = playhead.position(clip.id)
    stopPlayback()
    let session = drafts.removeValue(forKey: clip.id) ?? EditSession(clip: clip)
    session.startAt(position)
    editing = session
  }

  private var pendingRenameTask: Task<Void,Never>?
  @Published var migrating = false
  @Published var migrationSheet = false
  @Published var migrationTarget: URL?
  @Published var renaming: Clip?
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
    includeArtifacts = defaults.object(forKey: "includeArtifacts") as? Bool ?? true
    cleanupAfterMerge = defaults.bool(forKey: "cleanupAfterMerge")
    personalMicrophones = defaults.dictionary(forKey: "personalMicrophones") as? [String: [String: UInt64]] ?? [:]
    let legacy = defaults.dictionary(forKey: "transcripts") as? [String: String] ?? [:]
    texts =
      defaults.dictionary(forKey: "transcriptHistory") as? [String: [String]]
      ?? legacy.mapValues { [$0] }
    var paths = defaults.stringArray(forKey: "projectsFallback") ?? defaults.stringArray(forKey: "recordings") ?? []
    let appID = Bundle.main.bundleIdentifier ?? "test"
    if defaults === UserDefaults.standard {
      let parent = URL.applicationSupportDirectory.appending(path: "VoXcribe")
      let old = parent.appendingPathComponent(appID + ".sqlite")
      let dbURL = parent.appendingPathComponent(appID + "-projects.sqlite")
      if !defaults.bool(forKey:"projectIndexReady"), defaults.object(forKey:"projectsFallback") == nil, defaults.bool(forKey: "catalogMigrated"),
         FileManager.default.fileExists(atPath: old.path), let rows = RecordingIndex(old, readOnly:true)?.load() {
        paths = rows.map(\.0).reversed()
        if defaults.object(forKey:"projectCatalogSnapshot") == nil {
          var snapshot: [String:Any] = ["recordings":paths]
          for name in ["transcriptHistory","transcripts","personalMicrophones","movieTranscriptVersions","movieRecordingTitles"] {
            snapshot[name] = defaults.object(forKey:name)
          }
          let backup = parent.appendingPathComponent(appID + "-before-0.22.plist")
          if !FileManager.default.fileExists(atPath:backup.path),
             let bytes = try? PropertyListSerialization.data(fromPropertyList:snapshot,format:.binary,options:0) {
            try? bytes.write(to:backup,options:.withoutOverwriting)
          }
          if FileManager.default.fileExists(atPath:backup.path) { defaults.set(true,forKey:"projectCatalogSnapshot") }
        }
      }
      index = RecordingIndex(dbURL)
    }
    if !defaults.bool(forKey: "projectIndexReady"), let db = index {
      if db.change(add: paths, replace: true) { defaults.set(true, forKey: "projectIndexReady") }
      else { index = nil }
    }
    let indexed = index?.load()
    if indexed == nil { index = nil }
    let rows = indexed ?? paths.reversed().map { ($0, nil as RecordingIndex.Metadata?) }
    let locations = index?.locations() ?? [:]
    var unique = Set<URL>()
    clips = rows.compactMap { path, info in
      let previous = URL(fileURLWithPath: path)
      let place = locations[path]
      let project = place.map { $0.locate(previous) } ?? ProjectFolder.find(previous)
      let file = project?.audio ?? previous
      guard unique.insert(file).inserted else { return nil }
      if let project {
        projects[file] = project
        metadata[file] = info
        texts[file.path] = project.files.map(\.path)
        if previous != file || place == nil {
          _ = index?.change(add:[file.path], remove:previous == file ? [] : [path], project:project)
        }
        return Self.clip(project, metadata: info)
      }
      if let place { return Clip(id: file, projectID: place.id, date: info?.date ?? Date(), missing: true) }
      metadata[file] = info
      return Clip(id: file, date: info?.date ?? Date(), fileSize: info?.size, seconds: info?.seconds ?? 0,
        source: info?.source ?? "Файл", done: texts[path]?.contains { RecordingAttachment($0) == .text } == true)
    }
    selection = newestID.map { [$0] } ?? []
    if let file = selection.first, let project = projects[file] { originalPath = project.version(project.info.current) }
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
      if projects[file] == nil, clips.contains(where: { $0.id == file && $0.projectID != nil }) { loading -= 1; continue }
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
          clip.date = projects[file]?.info.startedAt ?? info.date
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
    let provider = media.tracks.contains { $0.label.hasPrefix(MeetingLabel.telemost) } ? "Яндекс Телемост" : "Jitsi Meet"
    let source = media.isMeeting ? "\(provider) · дорожек: \(media.tracks.count)"
      : known.count == 2 ? "Оба источника" : (known.first?.label ?? "Файл")
    return .init(size: size, modified: modified, date: values.creationDate ?? modified,
      seconds: media.duration, source: source)
  }
  private func textPaths(_ file: URL) -> [String] {
    if let project = projects[file] {
      return project.info.versions.map { project.root.appendingPathComponent($0.file).path }
    }
    return (texts[file.path] ?? []).filter { RecordingAttachment($0) == .text }
  }
  func versions(_ file: URL) -> [URL] {
    textPaths(file).filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
  }
  func transcript(_ file: URL) -> URL? {
    textPaths(file).last { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
  }
  func hasArtifact(_ url: URL, for file: URL) -> Bool {
    texts[file.path]?.contains(url.path) == true
  }
  func noteText(_ path: URL, for file: URL, paired: Bool = false) {
    if var project = projects[file] {
      do {
        try project.register(path, paired: paired)
        try store(project)
      } catch { problem = error.localizedDescription }
      return
    }
    let sidecar = TranscriptArchive.sidecar(path).path
    texts[file.path]?.removeAll { $0 == path.path || (paired && $0 == sidecar) }
    if paired { texts[file.path, default: []].append(sidecar) }
    texts[file.path, default: []].append(path.path)
    saveLegacyLinks()
    if let index = clips.firstIndex(where: { $0.id == file }) { clips[index].done = true }
  }
  private func persist(add: [String] = [], remove: [String] = [], project: ProjectFolder? = nil) {
    if index?.change(add: add, remove: remove, project: project) == true { return }
    if index != nil {
      index = nil
      defaults.set(false, forKey: "projectIndexReady")
      problem = "Индекс недоступен. Список временно сохранён в настройках."
    }
    defaults.set(clips.reversed().map { $0.id.path }, forKey: "projectsFallback")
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
      selection = [selection.first ?? restore?.id ?? newestID].compactMap { $0 }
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
    guard !migrating else { return }
    if urls.contains(where:{ url in projects[url] != nil || ProjectFolder.root(for:url) != nil || clips.first(where:{ $0.id == url })?.projectID != nil }) {
      let managed = urls.compactMap { projects[$0] }
      guard managed.count == urls.count else {
        problem = "Выберите отдельно папки проектов и записи старого формата. Если папка недоступна, откройте её заново."
        return
      }
      do {
        for project in managed {
          if try !deleteFolder(project,job:job) { break }
        }
        if !multi && selection.isEmpty { selection = newestID.map { [$0] } ?? [] }
      } catch { problem = error.localizedDescription }
      return
    }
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
    var pins = defaults.dictionary(forKey:"movieTranscriptVersions") as? [String:String] ?? [:]
    for url in result.removed { texts.removeValue(forKey: url.path); pins[url.path] = nil }
    defaults.set(pins,forKey:"movieTranscriptVersions")
    saveLegacyLinks()
    forget(result.removed)
    if !multi && !showingLive && selection.isEmpty { selection = newestID.map { [$0] } ?? [] }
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
    for url in urls where projects[url] != nil { projects[url] = nil; texts[url.path] = nil }
    MovieTitleOverride.remove(urls, from: defaults)
    let removedPaths = Set(urls.map { $0.standardizedFileURL.path })
    if personalMicrophones.keys.contains(where: removedPaths.contains) {
      personalMicrophones = personalMicrophones.filter { !removedPaths.contains($0.key) }
    }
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
    seekGeneration += 1
    seeking = false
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
    // Only the latest seek may release the clock. Earlier seeks finish asynchronously.
    seekGeneration += 1
    let generation = seekGeneration
    seeking = true
    playhead.move(to: seconds, url: url)
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000),
      toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.seekGeneration == generation else { return }
        self.seeking = false
      }
    }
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
    startPlayer(url, from: playhead.position(url), play: true)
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
        guard let self, let active, self.player === active, !self.seeking, self.playing == url else { return }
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
  var canOfferCleanup: Bool {
    selection.allSatisfy { file in
      projects[file] == nil && ProjectFolder.root(for:file) == nil
        && !(texts[file.path] ?? []).contains { RecordingAttachment($0)?.isMedia != true }
        && clips.first(where:{ $0.id == file })?.projectID == nil
    }
  }

  func combine(in directory: URL, job: Transcription, joining: Set<Merge.Match.ID> = []) {
    let inputs = selection
    guard !merging, !deleting, !exporting, inputs.count > 1 else { return }
    let cleanup = cleanupAfterMerge && canOfferCleanup
    processing = ProcessingTime()
    merging = true
    Task {
      let result: URL
      let originals = cleanup ? (try? inputs.map(RecordingTrash.File.init)) : nil
      do {
        let expected = inputs.flatMap { file in
          (texts[file.path] ?? []).filter {
            ($0.hasSuffix(".screen.mp4") || $0.hasSuffix(".jitsi.mp4")) && $0 != ScreenMovie.movieURL(file).path
          }
        }
        let stage = try ProjectStage(in: directory)
        let merged = try await Merge.saveProject(inputs, in: stage.media, expectedVideos: Set(expected), joining: joining)
        let project = try stage.publish(try await stage.describe(merged.audio))
        result = project.audio
        register(project, select: false)
      } catch {
        processing = nil
        merging = false
        problem = error.localizedDescription
        return
      }
      multi = false
      selection = [result]
      query = ""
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

extension Recordings {
  func removeVersion(_ path: URL, for file: URL, job: Transcription, info: ProjectSummary) throws -> Bool {
    let sidecar = TranscriptArchive.sidecar(path)
    let paired = texts[file.path]?.contains(sidecar.path) == true && FileManager.default.fileExists(atPath: sidecar.path)
    let targets = paired ? [path, sidecar] : [path]
    func validate() throws {
      guard versions(file).contains(path), !deleting, pendingTrash == nil,
            !job.pendingEdits(for: path), job.allowsRemoval([file]), !movieJob.uses([file] + targets)
      else { throw Failure("Сохраните изменения и дождитесь окончания обработки проекта.") }
      if projects[file]?.version(projects[file]?.info.pinned) == path ||
          (defaults.dictionary(forKey: "movieTranscriptVersions") as? [String:String])?.values.contains(path.path) == true {
        throw Failure("Версия выбрана для субтитров. Сначала смените версию в монтаже видео.")
      }
      guard !texts.contains(where: { owner, paths in owner != file.path && targets.contains { paths.contains($0.path) } })
      else { throw Failure("Версия используется в другом проекте.") }
    }
    try validate()
    let stamps = try targets.map { try RecordingTrash.File($0) }
    let derived = info.versionDetails.filter { $0.value.base == path.path }
    let alert = NSAlert()
    alert.messageText = "Переместить версию в Корзину?"
    var detail = targets.map(\.lastPathComponent).joined(separator: "\n")
    if !derived.isEmpty {
      detail += "\n\nСвязанные версии останутся в проекте (\(derived.count))."
    }
    if transcript(file) == path { detail += "\nДля новых операций будет выбрана другая доступная версия, если она есть." }
    alert.informativeText = detail
    alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "В Корзину").hasDestructiveAction = true
    guard alert.runModal() == .alertSecondButtonReturn else { return false }
    try validate()
    for stamp in stamps { try stamp.validate() }
    var trashed: NSURL?
    try FileManager.default.trashItem(at: path, resultingItemURL: &trashed)
    if paired {
      do { try FileManager.default.trashItem(at: sidecar, resultingItemURL: nil) }
      catch {
        if let trashed { try FileManager.default.moveItem(at: trashed as URL, to: path) }
        throw error
      }
    }
    if job.resultURL == path { job.reset() }
    if var project = projects[file] {
      let id = project.versionID(path)
      project.info.versions.removeAll { $0.id == id }
      if project.info.current == id { project.info.current = nil }
      try store(project)
    }
    texts[file.path]?.removeAll { item in targets.contains { $0.path == item } }
    saveLegacyLinks()
    if originalPath == path { originalPath = nil }
    if let index = clips.firstIndex(where: { $0.id == file }) { clips[index].done = transcript(file) != nil }
    return true
  }
}

extension Recordings {
  private static func clip(_ project: ProjectFolder, metadata: RecordingIndex.Metadata? = nil) -> Clip {
    let info = project.info
    return Clip(id: project.audio, projectID: info.id, projectTitle: info.title, originalName: info.sourceName,
      date: info.startedAt, fileSize: metadata?.size, seconds: info.duration,
      source: metadata?.source ?? "Файл", done: !info.versions.isEmpty)
  }

  func register(_ project: ProjectFolder, replacing old: URL? = nil, select: Bool = true) {
    let file = project.audio
    let before = selection
    if let old, old != file, clips.contains(where:{ $0.id == old }) {
      clips.removeAll { $0.id == file }
    }
    if let old, old != file {
      if let data = browsing[old] { browsing[file] = (data.0,project.version(project.info.current),data.2) }
      if selection.first == old { browsing[file] = (projectSection,project.version(project.info.current),projectLane) }
      stopIfLoaded([old])
      projects[old] = nil
      pending.removeAll { $0 == old }
      metadata[old] = nil
      movieChoices[old] = nil
      browsing[old] = nil
    }
    projects[file] = project
    texts[file.path] = project.files.map(\.path)
    if let i = clips.firstIndex(where: { $0.id == file || $0.id == old }) {
      clips[i] = Self.clip(project)
    } else { clips.insert(Self.clip(project), at: 0) }
    persist(add: [file.path], remove: old.flatMap { $0 == file ? nil : [$0.path] } ?? [], project: project)
    if let old {
      selection = before.map { $0 == old ? file : $0 }
      if before.first == old { originalPath = project.version(project.info.current) }
      if old != file { browsing[old] = nil }
    } else if !multi && (select || (selection.isEmpty && !showingLive)) {
      selection = [file]
      if select { query = "" }
    }
    pending.insert(file, at: pending.startIndex)
    pump()
  }

  func updateProject(_ file: URL, _ change: (inout ProjectManifest) -> Void) {
    guard var project = projects[file] else { return }
    change(&project.info)
    do { try store(project) } catch { problem = error.localizedDescription }
  }
  private func store(_ project: ProjectFolder) throws {
    guard try ProjectFolder.open(project.root).info.id == project.info.id else {
      throw Failure("Папка проекта изменилась. Откройте её заново.")
    }
    try project.write()
    projects[project.audio] = project
    texts[project.audio.path] = project.files.map(\.path)
  }

  private func saveLegacyLinks() {
    let local = Set(projects.keys.map(\.path))
    defaults.set(texts.filter { !local.contains($0.key) }, forKey: "transcriptHistory")
  }
  func saveVersion(_ url: URL, for file: URL, archive: TranscriptArchive) throws {
    guard var project = projects[file] else { noteText(url, for: file, paired: true); return }
    try project.register(url, paired: true, archive: archive, parent: archive.parentFile.flatMap(UUID.init(uuidString:)))
    try store(project)
    if let index = clips.firstIndex(where: { $0.id == file }) { clips[index].done = true }
  }
  func textLocation(for file: URL) throws -> URL {
    if let project = projects[file] {
      return try project.directory("Transcripts").appendingPathComponent(UUID().uuidString + ".txt")
    }
    return Transcription.textPath(for: file)
  }
}


extension Recordings {
  var legacy: [Clip] { clips.filter { $0.projectID == nil } }
  func inspectLegacy(_ row: Clip) throws -> ProjectMigration {
    let file = row.id
    let pin = (defaults.dictionary(forKey:"movieTranscriptVersions") as? [String:String])?[file.path]
    return try ProjectMigration(file:file, date:row.date,
      links:(texts[file.path] ?? []).map { URL(fileURLWithPath:$0) },
      personal:personalMicrophones[file.standardizedFileURL.path] ?? [:], pin:pin, defaults:defaults)
  }
  func readyToMove(_ file: URL, job: Transcription, allowMulti: Bool = false) -> Bool {
    job.allowsRemoval([file]) && !movieJob.uses([file]) && !hasAudioEdits(file)
      && !versions(file).contains(where:job.pendingEdits) && !(job.media?.url == file && job.hasUnsavedEdits)
      && !exporting && !merging && !deleting && (allowMulti || !multi) && job.importing == nil
      && movieEditor?.url != file && editing?.clip.id != file
  }

  func finishMigration(_ project: ProjectFolder, source: URL, job: Transcription) {
    var map = defaults.dictionary(forKey:"migratedProjects") as? [String:String] ?? [:]
    map[project.info.id.uuidString] = source.path
    defaults.set(map, forKey:"migratedProjects")
    if job.media?.url == source { job.reset() }
    register(project, replacing:source)
  }

  func restoreLegacy(_ job: Transcription) {
    let map = defaults.dictionary(forKey:"migratedProjects") as? [String:String] ?? [:]
    let pairs = projects.compactMap { file, project -> (URL,URL)? in
      guard let path = map[project.info.id.uuidString], FileManager.default.fileExists(atPath:path) else { return nil }
      return (file,URL(fileURLWithPath:path))
    }
    guard !pairs.isEmpty else { problem = "Доступных исходников для возврата нет."; return }
    guard pairs.allSatisfy({ readyToMove($0.0, job:job) }) else { problem = "Сохраните правки и дождитесь завершения задач."; return }
    let alert = NSAlert()
    alert.messageText = "Вернуть исходные записи в список?"
    alert.informativeText = "Проектов — \(pairs.count). Новые папки с правками останутся на диске. Их можно открыть снова через меню «Файл»."
    alert.addButton(withTitle:"Отмена")
    alert.addButton(withTitle:"Вернуть")
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    for (file, old) in pairs {
      if job.media?.url == file { job.reset() }
      add(old, select:false)
      forget([file])
    }
    selection = newestID.map { [$0] } ?? []
  }

  func openProject(_ directory: URL, job: Transcription, select: Bool = true) throws {
    var project = try ProjectFolder.open(directory)
    if let old = clips.first(where: { $0.projectID == project.info.id }) {
      if old.id.standardizedFileURL == project.audio.standardizedFileURL && !old.missing {
        if select { selection = [old.id]; query = "" }
        return
      }
      if FileManager.default.fileExists(atPath: old.id.path), old.id.standardizedFileURL != project.audio.standardizedFileURL {
        let alert = NSAlert()
        alert.messageText = "Такая копия проекта уже открыта"
        alert.informativeText = "Присвоить папке «\(directory.lastPathComponent)» новый идентификатор? Изменится только эта копия."
        alert.addButton(withTitle:"Пропустить")
        alert.addButton(withTitle:"Открыть как копию")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        project.info.id = UUID()
        project.info.migratedFrom = nil
        try project.write()
      } else {
        guard readyToMove(old.id,job:job) else { throw Failure("Проект занят.") }
        if job.media?.url == old.id { job.reset() }
        register(project,replacing:old.id)
        if select { selection = [project.audio] }
        return
      }
    }
    register(project,select:select)
  }
  func chooseProject(_ job: Transcription, scan: Bool = false) {
    guard !multi, !merging, !deleting, !job.inEditor else { problem = "Сначала вернитесь к проекту."; return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = scan ? "Найти проекты" : "Открыть"
    panel.message = scan ? "Проверим вложенные папки первого уровня." : "Выберите папку с project.json."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      if !scan { try openProject(url, job:job); return }
      let folders = try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil,
        options:.skipsHiddenFiles).filter { FileManager.default.fileExists(atPath:$0.appendingPathComponent("project.json").path) }
      guard !folders.isEmpty else { throw Failure("В этой папке нет проектов VoXcribe.") }
      var issues = [String]()
      for folder in folders {
        do { try openProject(folder,job:job,select:false) }
        catch { issues.append(folder.lastPathComponent + " — " + error.localizedDescription) }
      }
      if !issues.isEmpty { problem = issues.joined(separator:"\n") }
    } catch { problem = error.localizedDescription }
  }

  func resumeRenames(_ job: Transcription) {
    guard pendingRenameTask == nil, projects.values.contains(where:{ $0.info.renamePending == true }) else { return }
    pendingRenameTask = Task { [weak self,weak job] in
      defer { self?.pendingRenameTask = nil }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds:1_000_000_000)
        guard let self, let job else { return }
        let pending = projects.values.filter { $0.info.renamePending == true }
        if pending.isEmpty { return }
        for project in pending where !migrating && readyToMove(project.audio,job:job) && job.displayedURL != project.audio {
          do { try moveProject(project,job:job) }
          catch { problem = error.localizedDescription; return }
        }
      }
    }
  }

  func rename(_ file: URL, to title: String, job: Transcription) throws {
    guard var project = projects[file] else { throw Failure("Откройте папку проекта.") }
    project.info.title = try ProjectFolder.clean(title)
    project.info.renamePending = true
    try store(project)
    if let i = clips.firstIndex(where:{ $0.id == file }) { clips[i].projectTitle = project.info.title }
    query = ""
    if readyToMove(file,job:job) && job.displayedURL != file { try moveProject(project,job:job) }
    else { resumeRenames(job) }
  }

  private func moveProject(_ pending: ProjectFolder,job:Transcription) throws {
    var project = pending
    let file = project.audio
    guard try ProjectFolder.open(project.root).info.id == project.info.id else {
      throw Failure("Папка изменилась. Откройте проект заново.")
    }
    let destination = try project.destination()
    if destination.path != project.root.path {
      if job.media?.url == file { job.reset() }
      stopIfLoaded([file])
      do { try FileManager.default.moveItem(at:project.root,to:destination) }
      catch {
        throw Failure("Название сохранено. Папка осталась по адресу \(project.root.path). Повторите переименование после проверки доступа.")
      }
      project = ProjectFolder(root:destination,info:project.info)
    }
    register(project,replacing:file)
    project.info.renamePending = nil
    try store(project)
  }

  func deleteFolder(_ project: ProjectFolder, job: Transcription) throws -> Bool {
    let file = project.audio
    guard readyToMove(file,job:job,allowMulti:true) else { throw Failure("Проект занят. Завершите обработку и сохраните правки.") }
    let fm = FileManager.default
    let root = project.root
    let resolved = root.resolvingSymlinksInPath().standardizedFileURL.path
    guard resolved != "/", !fm.homeDirectoryForCurrentUser.path.hasPrefix(resolved + "/"),
          fm.homeDirectoryForCurrentUser.path != resolved,
          !clips.contains(where:{ $0.id != file && $0.id.resolvingSymlinksInPath().path.hasPrefix(resolved + "/") })
    else { throw Failure("В папке есть другие проекты или пользовательские данные.") }
    for (owner, paths) in texts where owner != file.path {
      if paths.contains(where:{ $0.hasPrefix(root.path + "/") }) {
        throw Failure("Файлы в папке используются в другой записи.")
      }
    }
    let known = Set(([file, project.manifest] + project.files).map(\.path) + [root.appendingPathComponent("Edit/video.json").path])
    func inventory() throws -> [String: Int] {
      guard try ProjectFolder.open(root).info.id == project.info.id else { throw Failure("Папка проекта изменилась.") }
      var items = [String:Int]()
      func visit(_ folder: URL) throws {
        for path in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.fileSizeKey,.isDirectoryKey,.isSymbolicLinkKey]) {
          let flags = try path.resourceValues(forKeys:[.fileSizeKey,.isDirectoryKey,.isSymbolicLinkKey])
          if flags.isDirectory == true && flags.isSymbolicLink != true {
            if fm.fileExists(atPath:path.appendingPathComponent("project.json").path) { throw Failure("Внутри есть другой проект.") }
            try visit(path)
          } else { items[path.path] = flags.fileSize ?? 0 }
        }
      }
      try visit(root)
      return items
    }
    let all = try inventory()
    let extra = all.keys.filter { !known.contains($0) && ($0 as NSString).lastPathComponent != ".DS_Store" }
    let alert = NSAlert()
    alert.messageText = "Переместить проект «\(project.info.title)» в Корзину?"
    alert.informativeText = "\(root.path)\nФайлов — \(all.count) · \(bytesText(Int64(all.values.reduce(0,+))))\nБудет перемещена вся папка проекта."
    alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "В Корзину").hasDestructiveAction = true
    if !extra.isEmpty {
      alert.informativeText += "\nВ папке есть дополнительные файлы, включая возможные экспорты."
      let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:400,height:125))
      let view = NSTextView(frame:scroll.bounds)
      view.string = extra.sorted().map { String($0.dropFirst(root.path.count+1)) }.joined(separator:"\n")
      view.isEditable = false
      view.isVerticallyResizable = true
      scroll.documentView = view
      scroll.hasVerticalScroller = true
      alert.accessoryView = scroll
      alert.showsSuppressionButton = true
      alert.suppressionButton?.title = "Удалить и эти файлы"
    }
    guard alert.runModal() == .alertSecondButtonReturn else { return false }
    guard extra.isEmpty || alert.suppressionButton?.state == .on else { throw Failure("Проект оставлен на месте. Подтвердите удаление дополнительных файлов.") }
    guard try inventory() == all, readyToMove(file,job:job,allowMulti:true) else { throw Failure("Проект изменился. Повторите выбор.") }
    stopIfLoaded([file])
    try fm.trashItem(at:root,resultingItemURL:nil)
    if job.media?.url == file { job.reset() }
    forget([file])
    return true
  }
}
