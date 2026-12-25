import SwiftUI

struct LanguageLaunch: Identifiable {
  let id = UUID()
  let media: Media
  let source: URL
  let normalize: Bool
  let original: LanguageOrigin?
}

@MainActor final class LanguageWork: ObservableObject {
  var audio: URL { launch.media.url }
  let launch: LanguageLaunch
  let source: LanguagePlan
  @Published var progress = "Подключение…"
  @Published var task: Task<Void,Never>?
  var draft: LanguageDraft?
  var result: LanguagePlan.Result?
  var issue = ""
  init(launch: LanguageLaunch, source: LanguagePlan) {
    self.launch = launch
    self.source = source
  }
}

struct LanguageProgress: View {
  @ObservedObject var job: Transcription
  @ObservedObject var work: LanguageWork
  var onOpen: () -> Void = {}
  var body: some View {
    HStack {
      Image(systemName:"sparkles").foregroundStyle(Color.accentColor)
      VStack(alignment:.leading) {
        Text(work.task != nil ? work.progress : work.issue.isEmpty ? "Готово к проверке" : "Обработка остановлена")
        Text(work.audio.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      if let task = work.task { Button("Стоп") { task.cancel() } }
      else {
        Button("Открыть") {
          onOpen()
          job.resumeLanguage(work)
        }.disabled(job.locked || job.phase == .preparing || job.files.multi || job.files.editing?.saving == true)
        Button { job.languageWork = nil } label: { Image(systemName:"xmark") }.help("Скрыть. Обработанные блоки останутся в черновике.")
      }
    }.padding(9).background(.blue.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
  }
}

struct DictionaryPriority: View {
  let items: [LanguageDictionary]
  @Binding var priority: UUID?

  var body: some View {
    if items.count > 1, let first = items.first {
      VStack(alignment: .leading, spacing: 6) {
        Picker("Приоритет при объединении", selection: Binding(
          get: { items.first(where: { $0.id == priority })?.id ?? first.id },
          set: { priority = $0 }
        )) {
          ForEach(items) { item in Text(item.name).tag(item.id) }
        }.fixedSize(horizontal: false, vertical: true)
        Text("Словари объединятся на один запуск. При совпадении вариантов будет использовано написание из выбранного словаря.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

struct LanguageSheet: View {
  @Environment(\.workspaceSize) private var workspace
  @ObservedObject var job: Transcription
  private var media: Media { launch.media }
  let launch: LanguageLaunch
  @ObservedObject private var store = LanguageStore.shared
  @Environment(\.dismiss) private var dismiss
  @ViewState private var options: LanguageOrigin
  @ViewState private var selected = Set<UUID>()
  @ViewState private var priority: UUID?
  @ViewState private var frozen = false
  @ViewState private var plan: LanguagePlan?
  @ViewState private var stage = 0
  @ViewState private var progress = ""
  @ViewState private var task: Task<Void,Never>?
  @ViewState private var issue = ""
  @ViewState private var checkpoint: URL?
  @ViewState private var resume = false
  @ViewState private var output = ""
  @ViewState private var completed: LanguagePlan.Result?
  @ViewState private var additional = ""
  @ViewState private var configure = false
  @ViewState private var confirmClose = false
  @ViewState private var profileOverride: UUID?
  @StateObject private var edits = LanguageEdits()
  @ViewState private var libraryTab = 0
  @ViewState private var firstOnly = false
  @ViewState private var index = 0
  private var library: LanguageLibrary { store.library }
  private var prompts: [LanguagePrompt] {
    library.prompts.filter { !$0.archived && $0.normalize == launch.normalize }
  }
  private var selectedDictionaries: [LanguageDictionary] {
    library.dictionaries.filter { selected.contains($0.id) }
  }
  private var versions: [URL] { job.files.versions(media.url) }
  private var folder: URL { LanguageLibrary.folder.appendingPathComponent("Drafts") }

  init(job: Transcription, launch: LanguageLaunch) {
    let media = launch.media
    self.job = job
    self.launch = launch
    let library = LanguageStore.shared.library
    let preferences = LanguageDialogOptions.load(normalize: launch.normalize)
    let recording = LanguageRecordingOptions.load(media.url, number: media.fileNumber, normalize: launch.normalize)
    let tracks = recording?.tracks.intersection(media.tracks.map(\.id))
      ?? Set(media.tracks.filter { $0.label.hasPrefix(MeetingLabel.prefix) }.map(\.id))
    var source = launch.source.path
    if let recording, recording.openedFrom == source, recording.source != source,
       job.files.versions(media.url).contains(where: { $0.path == recording.source }) {
      source = recording.source
    }
    let work = job.languageWork
    let settings = work?.source.origin ?? launch.original ?? preferences.resolve(
      in: library, normalize: launch.normalize, source: source, tracks: tracks)
    _firstOnly = ViewState(initialValue: launch.normalize && launch.original == nil && work == nil && preferences.firstOnly)
    _options = ViewState(initialValue:settings)
    if let work, work.launch.id == launch.id {
      _plan = ViewState(initialValue:work.result?.plan ?? work.source)
      _stage = ViewState(initialValue:work.result == nil ? 1 : 2)
      _output = ViewState(initialValue:work.result?.output ?? "")
      _checkpoint = ViewState(initialValue:try? work.source.checkpoint(in:LanguageLibrary.folder.appendingPathComponent("Drafts")))
      _resume = ViewState(initialValue:true)
      _issue = ViewState(initialValue:work.issue)
    }
    _frozen = ViewState(initialValue:launch.original != nil)
    _selected = ViewState(initialValue: Set(settings.glossaries.map(\.id)))
    _priority = ViewState(initialValue: settings.glossaries.first?.id)
  }

  private var preferences: LanguageDialogOptions {
    LanguageDialogOptions(profile: options.profile.id == library.preferred.id ? nil : options.profile.id,
      prompt: options.prompt.id, dictionaries: selected, priority: priority, anonymous: options.anonymous,
      gap: options.gap, wholeDictionary: options.wholeDictionary, transcript: options.transcript, firstOnly: firstOnly)
  }

  private var recordingOptions: LanguageRecordingOptions {
    LanguageRecordingOptions(fileNumber: media.fileNumber, openedFrom: launch.source.path,
      source: options.source, tracks: options.singleTracks)
  }

  private var needsCloseConfirmation: Bool {
    (stage == 2 && !launch.normalize) || (stage == 0 && !additional.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  var body: some View {
    VStack(alignment:.leading,spacing:14) {
      HStack {
        Label(launch.normalize ? "Нормализация текста" : "Новый артефакт",systemImage:"sparkles")
          .font(.title2.bold())
        Spacer()
        if task == nil {
          Button("Закрыть") {
            guard !configure || edits.confirmDiscard() else { return }
            if needsCloseConfirmation { confirmClose = true } else { dismiss() }
          }.actionStyle().controlSize(.large)
            .keyboardShortcut(configure || stage == 1 ? nil : .cancelAction)
        }
      }
      Divider()
      if task != nil {
        Spacer()
        ProgressView(progress).frame(maxWidth:.infinity)
        Spacer()
      } else if configure {
        Picker("Языковые модели", selection: $libraryTab) {
          Text("Подключения").tag(0)
          Text("Промпты").tag(1)
          Text("Словари").tag(2)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
        LanguageSettings(edits: edits, tab: libraryTab).id(libraryTab)
      } else if stage == 2, plan != nil {
        if launch.normalize, let group = plan?.groups.first {
          ScrollView {
            VStack(alignment:.leading,spacing:14) {
              Text("Проба · первая группа").font(.headline)
              NormalizationDiff(original:group.text,result:group.proposal)
              Divider()
              Text(verbatim:group.proposal).textSelection(.enabled)
            }.frame(maxWidth:.infinity,alignment:.leading)
          }
        }
        else {
          ScrollView {
            VStack(alignment:.leading,spacing:12) {
              Text("Документ готов").font(.headline)
              DocumentBody(text: output, markdown: options.prompt.markdown)
            }.frame(maxWidth:.infinity,alignment:.leading)
          }
        }
      } else {
        ScrollView {
          VStack(alignment:.leading,spacing:14) {
            if stage == 0 { setup }
            else if let plan { preview(plan) }
          }.padding(4).frame(maxWidth:.infinity,alignment:.leading)
        }
      }
      if !issue.isEmpty { Text(issue).foregroundStyle(.orange).textSelection(.enabled).lineLimit(4) }
      Divider()
      HStack {
        if task != nil {
          Spacer()
          if job.languageWork?.task != nil && !firstOnly {
            Button("В фоне") { dismiss() }.keyboardShortcut(.cancelAction)
          }
          Button("Остановить") { task?.cancel() }
        } else if configure {
          Button("К параметрам") {
            guard edits.confirmDiscard() else { return }
            for tab in 0...2 { edits.revert(tab) }
            configure = false
            if !frozen {
              options.profile = library.profiles.first { $0.id == profileOverride } ?? library.preferred
              if let current = prompts.first(where: { $0.id == options.prompt.id }) {
                options.prompt = current
                selected.formIntersection(library.dictionaries.map(\.id))
              } else { choose(prompts[0]) }
            }
          }.keyboardShortcut(edits.expanded ? nil : .cancelAction)
        } else if stage == 0 {
          Button("Настройки моделей") {
            profileOverride = preferences.profile
            configure = true
          }
          Spacer()
          Button("Проверить запрос") { prepare() }.buttonStyle(.borderedProminent).disabled(options.profile.model.isEmpty)
        } else if stage == 1 {
          Button("Назад") { stage = 0; issue = "" }.keyboardShortcut(.cancelAction)
          Spacer()
          if let completed, resume {
            Button("Открыть правки") {
              do { try showReview(completed,work:nil) } catch { issue = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
          } else {
            Button(options.profile.local ? "Запустить локально" : "Отправить и обработать") { run() }
              .buttonStyle(.borderedProminent).disabled(!matchesPreview)
          }
        } else {
          Button("К параметрам") { stage = 0; issue = "" }
          Spacer()
          if !launch.normalize {
            Button("Сохранить документ") { save() }.buttonStyle(.borderedProminent)
          }
        }
      }.controlSize(.large)
    }.padding(22).workspaceDialog(minimumWidth: 550)
      .onChange(of: preferences) { _, value in
        if !frozen && !configure { value.save(normalize: launch.normalize) }
      }
      .onChange(of: recordingOptions) { _, value in
        if !frozen && task == nil && stage == 0 { value.save(media.url, normalize: launch.normalize) }
      }
      .alert(stage == 2 ? "Закрыть документ без сохранения?" : "Закрыть окно и удалить разовые указания?",
             isPresented: $confirmClose) {
        Button("Вернуться", role: .cancel) {}
        Button("Закрыть без сохранения", role: .destructive) { dismiss() }
      }
      .interactiveDismissDisabled(task != nil || (configure && edits.unsaved) || needsCloseConfirmation)
      .onDisappear {
        if job.languageWork?.task == nil { task?.cancel() }
      }.onAppear {
        if job.languageWork?.launch.id == launch.id && job.languageWork?.task == nil { job.languageWork = nil }
      }
  }

  @ViewBuilder private var setup: some View {
    if frozen {
      Text("Повтор с сохранёнными параметрами").font(.headline)
      LanguageDetails(origin:options)
      Button("Выбрать текущие настройки") {
        frozen = false
        options.profile = library.preferred
        options.source = launch.source.path
        choose(prompts.first { $0.id == options.prompt.id } ?? prompts[0])
      }
    } else {
      Text("Версия расшифровки").font(.headline)
      Picker("Версия",selection:$options.source) {
        ForEach(versions,id:\.self) { url in Text(url.lastPathComponent).tag(url.path) }
      }.labelsHidden()
      Picker("Подключение",selection:Binding(get:{options.profile.id},set:{ id in
        if let p = library.profiles.first(where:{$0.id == id}) { options.profile = p }
      })) {
        ForEach(library.profiles) { p in Text(p.name+" · "+(p.model.isEmpty ? "выберите модель" : p.model)).tag(p.id) }
      }
      if options.profile.model.isEmpty {
        Text("Укажите адрес и модель в настройках подключений.").foregroundStyle(.orange)
      }
      Picker("Промпт",selection:Binding(get:{options.prompt.id},set:{ id in
        if let p = prompts.first(where:{$0.id == id}) { choose(p) }
      })) {
        ForEach(prompts) { p in Text(p.name+" · v\(p.revision)").tag(p.id) }
      }
      Text(options.prompt.body).font(.callout).foregroundStyle(.secondary)
      if !launch.normalize {
        Divider()
        inputOptions
        Divider()
      }
      Text("Дополнительные указания на этот запуск").font(.headline)
      TextEditor(text: $additional).font(.system(size: 15)).scrollContentBackground(.hidden)
        .frame(height: max(180, floor(workspace.height * 0.23))).padding(10).controlSurface().accessibilityLabel("Дополнительные указания")
      Divider()
      Text("Словари").font(.headline)
      DictionaryChecks(items:library.dictionaries,ids:$selected)
      DictionaryPriority(items: selectedDictionaries, priority: $priority)
      if !selected.isEmpty { Toggle("Отправлять также не найденные в тексте термины",isOn:$options.wholeDictionary) }
      if launch.normalize {
        Divider()
        Stepper("Объединять при паузе до \(options.gap.formatted()) с",value:$options.gap,in:0...5,step:0.25)
        DisclosureGroup("Дорожки с одним говорящим · \(options.singleTracks.count)") {
          ForEach(media.tracks) { track in
            Toggle(media.label(for:track),isOn:Binding(get:{options.singleTracks.contains(track.id)},set:{
              if $0 { options.singleTracks.insert(track.id) } else { options.singleTracks.remove(track.id) }
            }))
          }
        }
        Toggle("Проба на первой группе без сохранения",isOn:$firstOnly)
      }
      if launch.normalize { Toggle("Заменить имена в метках участников",isOn:$options.anonymous) }
      Text("Внутри реплик, инструкций и словарей могут остаться имена и другие личные данные.").font(.callout).foregroundStyle(.secondary)
    }
    if !options.profile.local {
      Text("При проверке VoXcribe запросит у API размер контекста. Текст встречи будет отправлен только после запуска.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }

  private var inputOptions: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Транскрипция для модели").font(.headline)
        Spacer()
        Picker("Формат транскрипции", selection: Binding(
          get: { options.transcript?.format },
          set: { choice in
            var fields = options.transcript ?? TranscriptExport()
            if let choice { fields.format = choice }
            options.transcript = choice == nil ? nil : fields
          })) {
          Text("JSON").tag(TranscriptExport.Format?.none)
          ForEach(TranscriptExport.Format.allCases, id: \.self) { format in
            Text(format.rawValue).tag(Optional(format))
          }
        }.labelsHidden().frame(width: 180).controlSize(.large)
      }
      if let fields = Binding($options.transcript) {
        TranscriptFields(options: fields)
      }
      if options.includesPeople {
        Toggle("Заменить имена в метках участников", isOn: $options.anonymous)
      }
      Text(options.transcript == nil
        ? "Время и участники включены. Из документа можно перейти к репликам по ссылкам [R1]."
        : "Для ссылок на реплики в документе выберите JSON.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }

  private func choose(_ p: LanguagePrompt) {
    options.prompt = p
    priority = nil
    selected = p.dictionaries.union(library.dictionaries.filter { $0.normal && launch.normalize }.map(\.id))
  }

  @ViewBuilder private func preview(_ p: LanguagePlan) -> some View {
    Label(options.profile.local ? "Локальный адрес" : "Внешний сервер",
      systemImage:options.profile.local ? "desktopcomputer" : "network").font(.headline)
    Text(options.profile.address+" · "+options.profile.model).textSelection(.enabled)
    Text(p.origin.contextSummary).foregroundStyle(.secondary)
    if let summary = p.origin.mergedSummary {
      Text(summary).foregroundStyle(.secondary)
    }
    Text(p.path.lastPathComponent).font(.headline)
    if !p.normalize {
      if frozen { Text("Транскрипция · " + p.origin.inputSummary) }
      else {
        inputOptions
          .onChange(of: options.transcript) { prepare() }
          .onChange(of: options.anonymous) { prepare() }
      }
    }
    Text("Групп · \(p.groups.count)    Блоков · \(p.blocks.count)    \(bytesText(Int64(p.blocks.reduce(0){$0+$1.request.size})))")
    Text("Будут переданы текст, инструкции и выбранные термины. Внутри текста могут остаться личные данные. Остановка не отзывает уже отправленные блоки.").foregroundStyle(.secondary)
    if !p.normalize && p.blocks.count > 1 {
      Text("Для сводки промежуточные ответы будут отправлены той же модели.")
      Text(p.origin.instructions[0]).font(.callout)
    }
    if let checkpoint, FileManager.default.fileExists(atPath:checkpoint.path) {
      Toggle(completed == nil ? "Продолжить с последнего проверенного блока" : "Открыть готовый результат без повторной отправки",isOn:$resume)
    }
    if p.blocks.count > 1 { Stepper("Блок \(index+1) из \(p.blocks.count)",value:$index,in:0...(p.blocks.count-1)) }
    if p.blocks.indices.contains(index) {
      let block = p.blocks[index].request
      Text(verbatim:block.system+"\n\n"+block.input).textSelection(.enabled).font(.callout)
        .frame(maxWidth:.infinity,alignment:.leading).padding(14).controlSurface()
    }
  }

  private var matchesPreview: Bool {
    guard let plan else { return false }
    return plan.origin.transcript == options.transcript && plan.origin.anonymous == options.anonymous
  }

  private func prepare() {
    guard task == nil else { return }
    issue = ""
    let path = URL(fileURLWithPath:options.source)
    guard !job.pendingEdits(for: path) else { issue = "Сначала сохраните правки выбранной версии."; return }
    guard versions.contains(path) else { issue = "Выберите доступную версию."; return }
    var settings = options
    if stage == 1, let plan {
      // Keep the exact instructions and dictionary used by a reopened background job.
      settings = plan.origin
      settings.transcript = options.transcript
      settings.anonymous = options.anonymous
    } else if !frozen {
      settings.glossaries = selectedDictionaries
      if let first = settings.glossaries.firstIndex(where: { $0.id == priority }) {
        let preferred = settings.glossaries.remove(at: first)
        settings.glossaries.insert(preferred, at: 0)
      }
      if !additional.isEmpty { settings.prompt.body += "\n"+additional }
    }
    let labels = media.tracks.map { media.label(for:$0) }, duration = media.duration
    let sample = firstOnly, dir = folder
    let refreshContext = stage == 0
    progress = refreshContext ? "Проверяем контекст модели…" : "Готовим запрос…"
    task = Task {
      defer { task = nil }
      do {
        if refreshContext {
          let tokens = try await LanguageAPI.context(for: settings.profile)
          settings.useModelContext(tokens)
          progress = "Готовим запрос…"
        }
        let resolved = settings
        let next = try await Task.detached {
          try LanguagePlan(path:path,labels:labels,duration:duration,origin:resolved,sample:sample)
        }.value
        try Task.checkCancellation()
        guard !frozen || next.origin.fingerprint == options.fingerprint else {
          throw Failure("Исходная версия изменилась. Выберите текущие настройки и другую основу.")
        }
        if path == job.resultURL && next.source != job.savedText {
          throw Failure("TXT изменён другой программой. Откройте запись заново.")
        }
        plan = next
        checkpoint = try next.checkpoint(in:dir)
        completed = sample ? nil : try next.completed(in:dir)
        resume = true
        index = 0
        stage = 1
      } catch {
        stage = 0
        issue = error.localizedDescription
      }
    }
  }

  private func run() {
    guard matchesPreview, let source = plan else { return }
    issue = ""
    progress = "Подключение…"
    let work = LanguageWork(launch: launch, source: source)
    job.languageWork = work
    task = Task {
      defer {
        work.task = nil
        if job.launch?.id == launch.id { job.languageWork = nil }
        else { job.objectWillChange.send() }
        task = nil
      }
      do {
        let result = try await source.run(in:folder,resume:resume,progress:{ value in
          Task { @MainActor in progress = value; work.progress = value }
        }) { request in try await LanguageAPI.call(source.origin.profile,request:request) }
        try Task.checkCancellation()
        if launch.normalize && !firstOnly {
          try showReview(result,work:work)
          return
        }
        work.result = result
        plan = result.plan
        output = result.output
        stage = 2
        if firstOnly { try? FileManager.default.removeItem(at:result.checkpoint) }
      } catch {
        issue = Task.isCancelled ? "Остановлено. Завершённые блоки сохранены локально." : error.localizedDescription
        work.issue = issue
        if !firstOnly { completed = try? source.completed(in:folder) }
        resume = true
      }
    }
    work.task = task
  }

  private func showReview(_ result: LanguagePlan.Result, work: LanguageWork?) throws {
    let draft = try LanguageDraft(audio:media.url,plan:result.plan)
    try draft.store()
    work?.draft = draft
    try? FileManager.default.removeItem(at:result.checkpoint)
    if job.launch?.id == launch.id {
      job.languageWork = nil
      job.presentReview(NormalizationReview(draft: draft, plan: result.plan))
      dismiss()
    }
  }

  private func save() {
    guard let result = plan, job.launch?.id == launch.id, !job.files.multi, job.files.editing?.saving != true,
      !job.files.deleting, job.files.pendingTrash == nil else { issue = "Проверьте запись и несохранённые правки."; return }
    do {
      try result.validate()
      let root = media.url.deletingLastPathComponent()
      var folder = root
      if !FileManager.default.isWritableFile(atPath:root.path) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        folder = selected
      }
      let paths = try result.origin.publish(output,beside:media.url,folder:folder == root ? nil : folder)
      job.showDocument(paths, for: media.url)
      if let checkpoint { try? FileManager.default.removeItem(at:checkpoint) }
      dismiss()
    } catch { issue = error.localizedDescription }
  }
}
