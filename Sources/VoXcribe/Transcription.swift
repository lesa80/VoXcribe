import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Transcription: ObservableObject {
  let files: Recordings
  private var task: Recognition?
  @Published var autoTranscribe = UserDefaults.standard.bool(forKey: "autoTranscribe") {
    didSet { UserDefaults.standard.set(autoTranscribe, forKey: "autoTranscribe") }
  }
  @Published var useVAD = UserDefaults.standard.object(forKey: "offlineVAD") as? Bool ?? true {
    didSet { UserDefaults.standard.set(useVAD, forKey: "offlineVAD") }
  }
  @Published var afterRecording = Set<SpeechModel>() {
    didSet { SpeechModel.saveAfterRecording(afterRecording) }
  }
  struct Request: Codable, Identifiable {
    struct ID: Hashable {
      let url: URL
      let model: SpeechModel
    }
    var id: ID { ID(url: url, model: model) }
    var url: URL
    var projectID: UUID?
    let model: SpeechModel
    let vad: Bool
    let language: String
    var refinement: Bool? = nil
  }
  // Unsupported model IDs must not invalidate other tasks in an older queue.
  private struct QueueEntry: Decodable {
    let request: Request?
    init(from decoder: Decoder) throws {
      request = try? Request(from: decoder)
    }
  }

  @Published private(set) var requests: [Request] = [] {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(requests), forKey: "recognitionQueue") }
  }
  @Published private(set) var autoClock: ProcessingTime?
  @Published private(set) var autoProgress: Double = -1
  private var autoTask: Recognition?
  private var exitOnCompletion = false
  var backgroundFile: URL? { requests.first?.url }
  var hasBackgroundWork: Bool { !requests.isEmpty }

  func enqueueSaved(_ url: URL, refine: Bool? = nil) {
    guard refine ?? autoTranscribe else { return }
    let selected = SpeechModel.recognizers.filter(afterRecording.contains)
    let missing = selected.filter { !$0.installed }
    if selected.isEmpty {
      problem = "Запись сохранена. Выберите модели в разделе «После записи»."
      return
    }
    if !missing.isEmpty {
      problem = "Запись сохранена. Пропущены неустановленные модели: " + missing.map(\.title).joined(separator: ", ")
    }
    let pending = Set(requests.map(\.id))
    let batch = selected.filter { !missing.contains($0) && !pending.contains(.init(url: url, model: $0)) }
    requests.append(contentsOf: batch.map { model in
      Request(url: url, projectID: files.projects[url]?.info.id, model: model,
              vad: model != .tiny && useVAD, language: model.recognitionLanguage(), refinement: refine)
    })
    runNext()
  }

  private func runNext() {
    guard task == nil, autoTask == nil else { return }
    guard let request = requests.first else {
      if exitOnCompletion {
        exitOnCompletion = false
        DispatchQueue.main.async { NSApp.terminate(nil) }
      }
      return
    }
    guard download?.model != request.model else { return }
    let worker = Recognition()
    autoTask = worker
    autoClock = ProcessingTime()
    autoProgress = -1
    Task { [self] in
      do {
        if let id = request.projectID, files.projects[request.url]?.info.id != id {
          throw Failure("Папка проекта недоступна. Найдите проект и повторите распознавание.")
        }
        let item = try await Media(request.url)
        guard autoTask === worker else { return }
        guard !item.defaultIDs.isEmpty else {
          throw Failure("Нет именных дорожек. Резерв можно выбрать вручную.")
        }
        try worker.start(
          item, ids: item.defaultIDs, model: request.model.rawValue, lang: request.language, vad: request.vad,
          onProgress: { [weak self] progress in
            if self?.autoTask === worker { self?.autoProgress = progress }
          },
          onFinish: { [weak self] result in
            DispatchQueue.main.async { self?.finishBackground(worker, result: result) }
          })
      } catch { finishBackground(worker, result: .failure(error)) }
    }
  }

  private func finishBackground(_ worker: Recognition, result: Result<TranscriptArchive, Error>) {
    guard autoTask === worker, let request = requests.first else { return }
    let url = request.url
    do {
      var output = try result.get()
      output.versionName = request.refinement == true ? "Уточнённая после записи" : "После записи"
      let path = try files.textLocation(for: url)
      try output.save(output.original, to: path)
      try files.saveVersion(path, for: url, archive: output)
      if media?.url == url && phase == .ready {
        loadDocument(output, saved: output.original, asChat: true)
        resultURL = path
        processing = autoClock
        processing?.finish()
        phase = .complete
      }
    } catch {
      exitOnCompletion = false
      problem =
        "\(request.model.title) · \(url.lastPathComponent). Не удалось получить расшифровку. "
        + error.localizedDescription
    }
    advanceBackground()
  }

  private func advanceBackground() {
    autoTask = nil
    autoClock = nil
    autoProgress = -1
    requests.removeFirst()
    runNext()
  }

  func suspendForExit() {
    autoTask?.cancel()
    autoTask = nil
    // The persisted head is removed only after the output is safely written.
  }

  func cancel(_ request: Request) {
    if request.id == requests.first?.id { cancelBackground() }
    else { requests.removeAll { $0.id == request.id } }
  }

  func cancelBackground() {
    guard hasBackgroundWork else { return }
    autoTask?.cancel()
    advanceBackground()
  }

  func exitAfterSaving() {
    if hasBackgroundWork { exitOnCompletion = true } else { NSApp.terminate(nil) }
  }

  @Published var processing: ProcessingTime?
  @Published var phase = Phase.idle
  @Published var problem: String?
  @Published var showing = false
  init(files: Recordings) {
    self.files = files
    refreshModels()
    restoreQueue()
  }

  private func restoreQueue() {
    if let data = UserDefaults.standard.data(forKey: "recognitionQueue"),
      let saved = try? JSONDecoder().decode([QueueEntry].self, from: data) {
      requests = saved.compactMap { entry in
        guard var request = entry.request, request.model != .vad else { return nil }
        if let id = request.projectID, let match = files.projects.values.first(where: { $0.info.id == id }) {
          request.url = match.audio
        }
        return request.url.isFileURL ? request : nil
      }
      runNext()
    }
  }

  @Published var setup: ModelSetup?
  @Published private(set) var models: [ModelInfo] = []
  @Published private(set) var download: ModelTransfer?
  @Published private(set) var downloadStage: ModelStore.Stage = .checking
  @Published private(set) var modelNotice: (id: SpeechModel, text: String, error: Bool)?
  @Published var autoModelsBusy = false
  private var downloadTask: Task<Void, Never>?
  @Published private(set) var loadSeconds: Double?
  var selectedModel: SpeechModel { SpeechModel(rawValue: engine) ?? .giga }

  private func available(_ model: SpeechModel) -> Bool {
    download?.model != model && models.contains { $0.id == model && $0.installed }
  }
  var canTranscribe: Bool { selectedModel != .vad && available(selectedModel) }
  var autoReady: Bool { available(.giga) && available(.vad) }

  func unavailableReason(_ model: SpeechModel) -> String? {
    if requests.contains(where: { $0.model == model }) {
      return "Модель занята автоматической транскрибацией"
    }
    if phase == .running && selectedModel == model { return "Идёт транскрибация" }
    if model == .vad && (phase == .running || requests.contains(where: \.vad)) {
      return "Дождитесь завершения транскрибации"
    }
    if model.automatic && autoModelsBusy { return "Выключите автозапись" }
    if download != nil { return "Дождитесь завершения загрузки" }
    return nil
  }

  func refreshModels() {
    models = SpeechModel.allCases.map(ModelInfo.init)
    let recognizers = models.filter { $0.installed && $0.id != .vad }
    if phase != .running && !recognizers.contains(where: { $0.id.rawValue == engine }) {
      engine = recognizers.first?.id.rawValue ?? SpeechModel.giga.rawValue
    }
    if let live = UserDefaults.standard.string(forKey: "liveModel"),
       !SpeechModel.recognizers.contains(where: { $0.rawValue == live }) {
      UserDefaults.standard.set(selectedModel.rawValue, forKey: "liveModel")
    }
    if afterRecording.isEmpty && (canTranscribe || UserDefaults.standard.object(forKey: "afterRecordingModels") != nil) {
      let saved = SpeechModel.afterRecording(fallback: selectedModel)
      if !saved.isEmpty { afterRecording = saved }
    }
  }

  func removeModel(_ model: SpeechModel) {
    guard unavailableReason(model) == nil else { return }
    Recognition.unload()
    do {
      try FileManager.default.trashItem(at: model.folder, resultingItemURL: nil)
      modelNotice = (model, "Модель перемещена в Корзину.", false)
    } catch { modelNotice = (model, error.localizedDescription, true) }
    refreshModels()
  }

  func reopenSetup() {
    refreshModels()
    modelNotice = nil
    setup = ModelSetup(installed: Set(models.filter(\.installed).map(\.id)), fromSettings: true)
  }
  var pendingSetup: [SpeechModel] {
    setup?.pending(excluding: Set(models.filter(\.installed).map(\.id))) ?? []
  }

  func installSetup() {
    guard setup != nil, download == nil else { return }
    refreshModels()
    installQueue(pendingSetup, select: false)
  }

  func install(_ model: SpeechModel, select: Bool = false) {
    installQueue([model], select: select)
  }

  private func installQueue(_ queue: [SpeechModel], select: Bool) {
    guard let first = queue.first, queue.allSatisfy({ unavailableReason($0) == nil }) else {
      return
    }
    modelNotice = nil
    let initial = ModelTransfer(first)
    downloadStage = .checking
    download = initial
    Recognition.unload()
    downloadTask = Task(priority: .utility) { [self] in
      defer {
        download = nil
        downloadTask = nil
        refreshModels()
        runNext()
      }
      for model in queue {
        guard !Task.isCancelled else { return }
        let transfer: ModelTransfer
        if model == first {
          transfer = initial
        } else {
          transfer = ModelTransfer(model)
          downloadStage = .checking
          download = transfer
        }
        do {
          let updating = model.installed
          var files = ModelAsset.list(model)
          if updating && model != .tiny { files = try await ModelAsset.latest(files) }
          let result = try await ModelStore.install(
            model, at: model.folder, files: files,
            updating: updating,
            stage: { [weak self] stage in
              DispatchQueue.main.async { [weak self] in
                guard let self, self.download === transfer else { return }
                self.downloadStage = stage
              }
            }, progress: { transfer.receive($0) })
          if select && phase != .running && model != .vad { engine = model.rawValue }
          if model != queue.last { refreshModels() }
          modelNotice = (
            model,
            result == .current
              ? "Установлена актуальная версия."
              : (updating ? "Модель обновлена." : "Модель загружена."), false
          )
        } catch {
          if !Task.isCancelled { modelNotice = (model, error.localizedDescription, true) }
          return
        }
      }
    }
  }
  func cancelDownload() { downloadTask?.cancel() }

  func stopDownloadBeforeQuit() async {
    guard let task = downloadTask else { return }
    task.cancel()
    await task.value
  }
  @Published var media: Media?
  @Published var ids = Set<Int>()
  @Published var engine = UserDefaults.standard.string(forKey: "engine") ?? "giga" {
    didSet { UserDefaults.standard.set(engine, forKey: "engine") }
  }
  @Published var progress: Double = -1
  private var archive: TranscriptArchive?
  private var rebuildTask: Task<Void, Never>?
  private var replacement: (NSRange, String)?
  @Published private(set) var document: TranscriptDocument?
  @Published var text = "" {
    didSet {
      if archive != nil { rebuild(debounce: true) }
    }
  }
  @Published private(set) var reply: ReplyDraft?

  func editReply(_ row: TranscriptDocument.Row) {
    guard chat, rebuildTask == nil, reply == nil, !row.removed, let document,
      document.rows.indices.contains(row.id), document.rows[row.id].sourceBody == row.sourceBody,
      document.rows[row.id].clean == row.clean else { return }
    reply = ReplyDraft(row)
  }

  func cancelReply() { reply = nil }

  func discardChanges() {
    guard reply == nil, resultURL != nil else { return }
    replaceText(savedText)
  }

  private func replaceText(_ updated: String) {
    text = updated
    let compare = (chat ? showChanges : review) && hasChanges
    if compare != review { review = compare }
    else { rebuild() }
  }

  @discardableResult
  func applyReply() -> Bool {
    guard let edit = reply else { return true }
    if !edit.changed { cancelReply(); return true }
    if let warning = edit.warning { problem = warning; return false }
    guard let updated = edit.row.replacingBody(in: text, with: edit.text) else {
      problem = "Текст изменился. Проверьте реплику перед сохранением."
      return false
    }
    reply = nil
    if let range = edit.row.sourceBody { replacement = (range, edit.text) }
    replaceText(updated)
    replacement = nil
    return true
  }

  @Published var chat = true {
    didSet {
      guard oldValue != chat else { return }
      if !chat && review { review = false }
      else { rebuild() }
    }
  }
  private var showChanges = UserDefaults.standard.object(forKey: "showTranscriptChanges") as? Bool ?? true
  func toggleReview() {
    review.toggle()
    showChanges = review
    UserDefaults.standard.set(showChanges, forKey: "showTranscriptChanges")
  }
  @Published var review = false { didSet { if oldValue != review { rebuild() } } }
  var hasChanges: Bool { archive.map { $0.original != text } ?? false }
  private func loadDocument(_ source: TranscriptArchive, saved: String, draft: String? = nil, asChat: Bool) {
    rebuildTask?.cancel()
    archive = nil
    document = nil
    review = false
    chat = asChat
    savedText = saved
    text = draft ?? saved
    archive = source
    if asChat && source.aligned == nil && showChanges && hasChanges { review = true } else { rebuild() }
  }
  // The project and the expanded text editor share pending edits and save changes as a copy.
  func prepareProjectText(_ item: Media, path: URL, archive source: TranscriptArchive, saved: String) {
    guard !locked, !showing, phase != .preparing, files.current?.id == item.url,
      reply == nil, files.versions(item.url).contains(path) else { return }
    if media?.url == item.url, resultURL == path, phase == .complete {
      if !chat { chat = true }
      return
    }
    reset()
    media = item
    ids = item.defaultIDs
    loadDocument(source, saved: saved, draft: edits.removeValue(forKey: path), asChat: true)
    resultURL = path
    phase = .complete
  }

  private func rebuild(debounce: Bool = false) {
    rebuildTask?.cancel()
    guard let media, let archive else { return }
    let previous = document
    if previous?.review != review || (!debounce && !chat && !review) { document = nil }
    rebuildTask = Task { [text, review, replacement] in
      if debounce { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled else { return }
      let next = await Task.detached(priority: .userInitiated) {
        TranscriptDocument(archive: archive, text: text,
          labels: media.tracks.map { media.label(for: $0) }, review: review, previous: previous, replacement: replacement)
      }.value
      guard !Task.isCancelled else { return }
      document = next
      files.playhead.bind(next, to: media.url)
      rebuildTask = nil
    }
  }

  func selectVersion(_ path: URL) {
    guard let media, phase == .complete, let current = resultURL, path != current,
      files.versions(media.url).contains(path) else { return }
    // open() validates the active reply and stores unfinished edits by version URL.
    open(media.url, existing: true, asChat: chat, version: path, keepPlayback: true)
  }
  @Published var resultURL: URL?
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
  @Published var importReview: ImportReview?
  @Published var exportedVideos = [URL]()
  @Published private(set) var importing: ImportJob?
  var canImport: Bool {
    !files.migrating && importReview == nil && importing == nil && phase != .preparing && !locked && !files.merging && !files.deleting
      && files.pendingTrash == nil && files.editing?.saving != true
  }

  func choose(in folder: URL, adding: Bool = false) {
    guard canImport else { return }
    let panel = NSOpenPanel()
    panel.title = adding ? "Добавить файлы к выбору" : "Импорт аудио и видео"
    panel.message = "На следующем шаге можно выбрать файлы и дорожки для сохранения."
    panel.prompt = "Далее"
    panel.allowedContentTypes = MediaImport.types
    panel.allowsMultipleSelection = true
    panel.level = .modalPanel
    NSApp.activate(ignoringOtherApps: true)
    if panel.runModal() == .OK { importFiles(panel.urls, in: folder, adding: adding) }
  }

  func importFiles(_ urls: [URL], in folder: URL, adding: Bool = false) {
    guard !urls.isEmpty, canImport else { return }
    var sources = [URL]()
    for url in urls {
      if url.hasDirectoryPath || url.lastPathComponent == "project.json" || FileManager.default.fileExists(atPath:url.appendingPathComponent("project.json").path) {
        do { try files.openProject(url.lastPathComponent == "project.json" ? url.deletingLastPathComponent() : url,job:self) }
        catch { problem = error.localizedDescription }
      } else { sources.append(url) }
    }
    guard !sources.isEmpty else { return }
    importReview = ImportReview(sources: sources, folder: folder, adding: adding)
  }

  func confirmImport(_ review: ImportReview, plans: [MediaImport.Plan]) {
    guard importReview?.id == review.id, !plans.isEmpty, plans.allSatisfy({ !$0.tracks.isEmpty }) else { return }
    importReview = nil
    guard canImport else { problem = "Завершите текущую операцию и повторите импорт."; return }
    let work = ImportJob(plans, folder: review.folder)
    importing = work
    let selection = files.selection
    let wasLive = files.showingLive
    let previous = displayedURL
    work.task = Task {
      defer { work.task = nil; importing = nil }
      var failures = [String]()
      var first: URL?
      for (index, plan) in plans.enumerated() {
        if Task.isCancelled { break }
        work.index = index
        work.progress = nil
        do {
          let stage = try plan.audio > 0 ? ProjectStage(in: review.folder) : nil
          let output = try await MediaImport.prepare(plan, in: stage?.media ?? review.folder) { progress in
            await MainActor.run { work.progress = progress }
          }
          guard let stage else {
            exportedVideos.append(output)
            continue
          }
          let date = try? plan.source.id.resourceValues(forKeys: [.creationDateKey]).creationDate
          let descriptor = try await stage.describe(output, name: plan.source.id.lastPathComponent, date: date)
          try Task.checkCancellation()
          let project = try stage.publish(descriptor)
          let file = project.audio
          files.register(project, select: false)
          if review.adding && files.multi && !files.merging && !files.confirm && !files.selection.contains(file) {
            files.selection.append(file)
          }
          if first == nil { first = file }
        } catch {
          if Task.isCancelled { break }
          failures.append(plan.source.id.lastPathComponent + " — " + error.localizedDescription)
        }
      }
      // A long conversion must not interrupt another project the user has since opened.
      if let first, !review.adding, !Task.isCancelled, !locked, phase != .preparing,
        !files.merging, !files.confirm, !files.exporting, files.showingLive == wasLive,
        previous == displayedURL, files.selection == selection || (selection.isEmpty && files.selection == [first]) {
        files.query = ""
        open(first, destination: .overview)
      }
      if !failures.isEmpty {
        let more = failures.count > 3 ? "\n\nЕщё файлов с ошибками — \(failures.count - 3)." : ""
        problem = failures.prefix(3).joined(separator: "\n\n") + more
      }
    }
  }

  func pendingEdits(for path: URL) -> Bool {
    edits[path] != nil || (resultURL == path && (modified || reply != nil))
  }
  func allowsRemoval(_ urls: [URL]) -> Bool {
    if let importing, !Set(importing.sources).isDisjoint(with: urls) { return false }
    if phase == .preparing || requests.contains(where: { urls.contains($0.url) }) { return false }
    guard let url = media?.url, urls.contains(url) else { return true }
    return phase != .running && !(phase == .complete && resultURL == nil)
  }
  private var loading: URL?
  private var loadID = UUID()
  private var edits: [URL: String] = [:]
  @Published private(set) var savedText = ""
  var modified: Bool { text != savedText }
  var hasUnsavedEdits: Bool { reply?.changed == true || modified || !edits.isEmpty || (phase == .complete && resultURL == nil) }
  var locked: Bool { phase == .running || (phase == .complete && resultURL == nil) }
  var displayedURL: URL? { files.movieEditor?.url ?? files.editing?.clip.id ?? (showing ? loading ?? media?.url : nil) }

  func showLive() {
    guard !files.multi, !files.exporting, !files.merging, !files.deleting,
      files.pendingTrash == nil, files.editing?.saving != true
    else { return }
    if phase == .preparing { reset() }
    files.stopPlayback()
    files.hideAudio()
    showing = false
    files.showingLive = true
  }

  var inEditor: Bool {
    !files.multi && (showing || files.editing != nil || files.movieEditor != nil)
  }
  var canReturnToProject: Bool { !files.exporting && files.editing?.saving != true }
  // A draft in another version or an inactive tab must not block the visible editor.
  var needsTranscriptSave: Bool {
    showing && files.editing == nil && files.movieEditor == nil
      && phase == .complete && (modified || resultURL == nil)
  }

  func backToList() {
    guard files.editing?.saving != true else { return }
    guard applyReply() else { return }
    if phase == .preparing { reset() }
    files.hideAudio()
    files.showingLive = false
    showing = false
  }

  func showAudio(_ clip: Clip) {
    guard files.editing?.saving != true else { return }
    if phase == .preparing { reset() }
    showing = false
    if !files.multi && files.current?.id != clip.id { files.selection = [clip.id] }
    files.edit(clip)
  }

  func revealJob() {
    guard files.editing?.saving != true else { return }
    files.hideAudio()
    files.showingLive = false
    if let media, !files.multi { files.selection = [media.url] }
    showing = true
  }

  enum Destination {
    case transcript, overview
  }

  func open(_ file: URL, existing: Bool = false, asChat: Bool = true,
            version: URL? = nil, destination: Destination = .transcript, keepPlayback: Bool = false) {
    guard !files.deleting && files.pendingTrash == nil && files.editing?.saving != true else {
      return
    }
    if locked {
      revealJob()
      return
    }
    guard applyReply() else { return }
    if files.multi { files.chooseMany() }
    files.hideAudio()
    files.showingLive = false
    if !keepPlayback || files.current?.id != file { files.stopPlayback() }
    reset()
    let request = loadID
    let autoRequested = requests.contains { $0.url == file }
    loading = file
    showing = destination != .overview
    processing = ProcessingTime()
    phase = .preparing
    Task {
      do {
        let item = try await Media(file)
        guard loadID == request else { return }
        processing = nil
        loading = nil
        media = item
        ids = item.defaultIDs
        if files.current?.id != file { files.add(file) }
        if case .overview = destination { reset(); return }
        if existing || autoRequested, let url = version ?? files.transcript(file) {
          let (saved, source) = try await Task.detached(priority: .userInitiated) {
            let saved = try String(contentsOf: url, encoding: .utf8)
            return (saved, TranscriptArchive.read(url, text: saved, duration: item.duration))
          }.value
          guard loadID == request else { return }
          loadDocument(source, saved: saved, draft: edits.removeValue(forKey: url), asChat: asChat)
          resultURL = url
          if case .transcript = destination { files.rememberVersion(url) }
          phase = .complete
          return
        }
        phase = .ready
      } catch {
        guard loadID == request else { return }
        reset()
        problem = error.localizedDescription
      }
    }
  }

  func reset() {
    guard phase != .running else { return }
    reply = nil
    if modified, let resultURL { edits[resultURL] = text }
    loadID = UUID()
    loading = nil
    media = nil
    ids = []
    rebuildTask?.cancel()
    archive = nil
    review = false
    text = ""
    document = nil
    files.playhead.bind(nil, to: nil)
    savedText = ""
    resultURL = nil
    progress = -1
    processing = nil
    phase = .idle
    showing = false
  }
  func cancel() {
    let old = task
    task = nil
    old?.cancel()
    runNext()
    processing = nil
    phase = .ready
    progress = -1
  }
  func transcribe() {
    guard !hasBackgroundWork, let media, phase == .ready, !ids.isEmpty else { return }
    guard canTranscribe, selectedModel.installed else {
      refreshModels()
      problem = "Модель недоступна. Проверьте выбранную модель."
      return
    }
    loadSeconds = nil
    processing = ProcessingTime()
    phase = .running
    progress = -1
    let job = Recognition()
    task = job
    do {
      try job.start(
        media, ids: ids, model: engine, lang: selectedModel.recognitionLanguage(), vad: selectedModel != .tiny && useVAD,
        onProgress: { [weak self] p in
          guard let self, self.task === job else { return }
          if self.progress < 0, let elapsed = self.processing?.seconds {
            self.loadSeconds = elapsed
            UserDefaults.standard.set(elapsed, forKey: "modelLoad." + self.engine)
          }
          self.progress = p
        },
        onFinish: { [weak self] outcome in
          DispatchQueue.main.async {
            guard let self, self.task === job else { return }
            self.task = nil
            defer { self.runNext() }
            switch outcome {
            case .failure(let e):
              self.processing = nil
              self.phase = .ready
              self.problem = e.localizedDescription
            case .success(let transcript):
              self.loadDocument(transcript, saved: transcript.original, asChat: true)
              self.phase = .complete
              self.saveText()
              self.processing?.finish()
            }
          }
        })
    } catch {
      task = nil
      processing = nil
      phase = .ready
      problem = error.localizedDescription
    }
  }
  static func textPath(for url: URL) -> URL {
    let base = url.deletingPathExtension()
    var path = base.appendingPathExtension("txt")
    var count = 1
    while FileManager.default.fileExists(atPath: path.path) || FileManager.default.fileExists(atPath: TranscriptArchive.sidecar(path).path) {
      count += 1
      path = base.deletingLastPathComponent().appendingPathComponent(
        base.lastPathComponent + " (\(count)).txt")
    }
    return path
  }
  func saveText(other: Bool = false) {
    guard applyReply(), let media, let archive else { return }
    var path: URL
    do { path = try files.textLocation(for: media.url) }
    catch { problem = error.localizedDescription; return }
    if other {
      guard
        let alt = savePanel(
          name: path.lastPathComponent, type: .plainText,
          folder: media.url.deletingLastPathComponent())
      else { return }
      path = alt
    }
    do {
      var copy = archive
      if let resultURL {
        if let project = files.projects[media.url] {
          copy.parentFile = project.versionID(resultURL)?.uuidString
        } else { copy.parentFile = resultURL.path }
        copy.versionName = "Ручная правка"
      }
      let output = try copy.save(text, to: path)
      if other, files.projects[media.url] != nil { return }
      try files.saveVersion(path, for: media.url, archive: output)
      self.archive = output
      savedText = text
      resultURL = path
      files.rememberVersion(path)
    } catch { if !other && files.projects[media.url] == nil { saveText(other: true) } else { problem = error.localizedDescription } }
  }
}
