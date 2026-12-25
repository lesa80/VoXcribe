import SwiftUI
typealias ViewState<Value> = SwiftUI.State<Value>
import UniformTypeIdentifiers

@MainActor final class LanguageStore: ObservableObject {
  static let shared = LanguageStore()
  @Published private(set) var library = LanguageLibrary()
  @Published var error = ""
  private var readFailed = false
  private init() {
    do { library = try LanguageLibrary.read() }
    catch { readFailed = true; self.error = "Не удалось прочитать библиотеку. " + error.localizedDescription }
  }
  func update(_ change: (inout LanguageLibrary) throws -> Void) throws {
    guard !readFailed else { throw Failure("Проверьте файл library.json перед изменением библиотеки.") }
    var next = library
    try change(&next)
    try next.save()
    library = next
  }
}

struct DictionaryChecks: View {
  let items: [LanguageDictionary]
  @Binding var ids: Set<UUID>
  var body: some View {
    ForEach(items) { item in
      Toggle("\(item.name) · \(item.entries.count)",isOn:Binding(get:{ids.contains(item.id)},set:{
        if $0 { ids.insert(item.id) } else { ids.remove(item.id) }
      })).toggleStyle(.checkbox)
    }
  }
}

// One in-memory draft per section. Switching sections never reloads a field being edited.
@MainActor final class LanguageEdits: ObservableObject {
  @Published var expanded = false
  func collapseEditor() -> Bool {
    guard expanded else { return false }
    expanded = false
    return true
  }

  @Published var profile: LanguageProfile {
    didSet {
      if profile.id != oldValue.id || profile.address != oldValue.address || profile.token != oldValue.token {
        secret = ""
        refreshCatalogue()
      }
    }
  }
  @Published var primary: Bool
  @Published var secret = "" {
    didSet { if secret != oldValue { refreshCatalogue() } }
  }
  @Published var prompt: LanguagePrompt
  @Published var dict: LanguageDictionary
  @Published var csv: String
  // A request identity that never includes the API key.
  @Published private(set) var catalogueID = UUID()
  func refreshCatalogue() { catalogueID = UUID() }
  private let defaults: UserDefaults
  private var baseProfile: LanguageProfile
  private var basePrimary: Bool
  private var basePrompt: LanguagePrompt
  private var baseDictionary: LanguageDictionary
  private var baseCSV: String

  init(library supplied: LanguageLibrary? = nil, defaults: UserDefaults = .standard) {
    let library = supplied ?? LanguageStore.shared.library
    self.defaults = defaults
    func last<T: Identifiable>(_ items: [T], _ key: String) -> T? where T.ID == UUID {
      let id = defaults.string(forKey: key)
      return items.first { $0.id.uuidString == id }
    }
    let first = last(library.dictionaries, "editedDictionary") ?? library.dictionaries.first ?? LanguageDictionary(name: "", entries: [])
    let connection = last(library.profiles, "editedProfile") ?? library.preferred
    let instruction = last(library.prompts, "editedPrompt") ?? library.prompts[0]
    profile = connection
    primary = connection.id == library.preferred.id
    prompt = instruction
    dict = first
    csv = first.csv
    baseProfile = connection
    basePrimary = connection.id == library.preferred.id
    basePrompt = instruction
    baseDictionary = first
    baseCSV = first.csv
  }

  func changed(_ tab: Int) -> Bool {
    switch tab {
    case 0: return profile != baseProfile || primary != basePrimary || !secret.isEmpty
    case 1: return prompt != basePrompt
    default: return dict.name != baseDictionary.name || dict.normal != baseDictionary.normal || csv != baseCSV
    }
  }

  var unsaved: Bool { (0...2).contains(where: changed) }

  func confirmDiscard(_ tab: Int? = nil) -> Bool {
    let titles = ["Подключения", "Промпты", "Словари"]
    let names = titles.indices.filter { (tab == nil || tab == $0) && changed($0) }.map { titles[$0] }
    guard !names.isEmpty else { return true }
    let alert = NSAlert()
    alert.messageText = "Отменить несохранённые изменения?"
    alert.informativeText = names.joined(separator: ", ") + ". Вернитесь к редактированию, чтобы сохранить изменения."
    alert.addButton(withTitle: "Вернуться").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Не сохранять").hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
  }

  func load(_ value: LanguageProfile) {
    profile = value
    primary = LanguageStore.shared.library.preferred.id == value.id
    baseProfile = profile
    basePrimary = primary
    secret = ""
    defaults.set(value.id.uuidString, forKey: "editedProfile")
  }

  func load(_ value: LanguagePrompt) {
    prompt = value
    basePrompt = value
    defaults.set(value.id.uuidString, forKey: "editedPrompt")
  }

  func load(_ value: LanguageDictionary) {
    dict = value
    csv = value.csv
    baseDictionary = value
    defaults.set(value.id.uuidString, forKey: "editedDictionary")
    baseCSV = csv
  }

  func revert(_ tab: Int) {
    switch tab {
    case 0: load(baseProfile)
    case 1: load(basePrompt)
    default: load(baseDictionary)
    }
  }

  func save(_ tab: Int) throws {
    let store = LanguageStore.shared
    switch tab {
    case 0:
      _ = try profile.endpoint("models")
      let old = store.library.profiles.first { $0.id == profile.id }
      if profile.token {
        if secret.isEmpty { _ = try profile.secret() }
        else { try profile.store(secret) }
      }
      try store.update { library in
        let preferred = library.preferred.id
        if let i = library.profiles.firstIndex(where: { $0.id == profile.id }) {
          library.profiles[i] = profile
        } else { library.profiles.append(profile) }
        library.primary = primary ? profile.id : preferred
      }
      load(profile)
      if let old, old.token && (!profile.token || old.address != profile.address) { try old.forget() }
    case 1:
      var copy = prompt
      try store.update { library in
        if let i = library.prompts.firstIndex(where: { $0.id == copy.id }) {
          let old = library.prompts[i]
          library.history.append(old)
          copy.revision = old.revision + 1
          library.prompts[i] = copy
        } else { library.prompts.append(copy) }
      }
      load(copy)
    default:
      var copy = dict
      copy.entries = try LanguageDictionary.parse(csv)
      guard !copy.entries.isEmpty else { throw Failure("Добавьте хотя бы один термин.") }
      try store.update { library in
        if let i = library.dictionaries.firstIndex(where: { $0.id == copy.id }) {
          copy.revision = library.dictionaries[i].revision + 1
          library.dictionaries[i] = copy
        } else { library.dictionaries.append(copy) }
      }
      load(copy)
    }
  }
}

struct LanguageSettings: View {
  @ObservedObject var edits: LanguageEdits
  let tab: Int
  @ObservedObject private var store = LanguageStore.shared
  @ViewState private var message = ""
  @ViewState private var failure = false
  @ViewState private var deleting = false
  @ViewState private var request: Task<Void, Never>?
  @ViewState private var loadedID: UUID?
  @ViewState private var catalogue = [LanguageModel]()
  private var loading: Bool { loadedID != edits.catalogueID }
  private var models: [LanguageModel] { loading ? [] : catalogue }
  private var selectedModel: LanguageModel? { models.first { $0.id == profile.model } }
  private var lib: LanguageLibrary { store.library }
  private var profile: LanguageProfile { edits.profile }
  private var prompt: LanguagePrompt { edits.prompt }
  private var dict: LanguageDictionary { edits.dict }
  private var busy: Bool { request != nil }
  private var savedProfile: LanguageProfile? { lib.profiles.first { $0.id == profile.id } }
  private var invalid: String? {
    func empty(_ text: String) -> Bool { !text.contains { !$0.isWhitespace } }
    switch tab {
    case 0:
      if empty(profile.name) { return "Укажите название подключения" }
      if empty(profile.address) { return "Укажите адрес API" }
      if selectedModel == nil { return loading ? "Загружаем модели…" : models.isEmpty ? "Список моделей недоступен" : "Выберите модель" }
    case 1:
      if empty(prompt.name) { return "Дайте промпту название" }
      if empty(prompt.body) { return "Добавьте инструкцию" }
    default:
      if empty(dict.name) { return "Дайте словарю название" }
      if empty(edits.csv) { return "Добавьте термины" }
    }
    return nil
  }

  var body: some View {
    GeometryReader { bounds in
      let narrow = bounds.size.width < 570
      let height = max(290, bounds.size.height - (narrow ? 340 : 285))
      VStack(alignment: .leading, spacing: 12) {
        if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
        if tab == 0 {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) { connection }
              .frame(maxWidth: .infinity, alignment: .leading).padding(3).disabled(busy)
          }
          .task(id: edits.catalogueID) { await loadCatalogue() }
        } else if edits.expanded {
          textArea(height: nil)
        } else if bounds.size.width >= 780 && bounds.size.height >= 440 {
          libraryHeader(false)
          HStack(alignment: .top, spacing: 20) {
            textArea(height: nil)
            Divider()
            ScrollView {
              VStack(alignment: .leading, spacing: 16) {
                Text("Параметры").font(.title3.bold()).frame(height: 34)
                parameters
              }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.frame(width: min(330, max(265, bounds.size.width * 0.31)))
          }
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              libraryHeader(narrow)
              textArea(height: height)
              parameters
            }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
          }
        }
        Divider()
        if !message.isEmpty {
          Label(message, systemImage: failure ? "exclamationmark.triangle" : "checkmark.circle")
            .foregroundStyle(failure ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        actions(narrow)
      }
    }.controlSize(.large)
      .onDisappear { request?.cancel(); request = nil; edits.expanded = false }
      .onReceive(edits.objectWillChange) { _ in
        if !message.isEmpty { message = "" }
      }
      .alert("Удалить подключение?", isPresented: $deleting) {
        Button("Отмена", role: .cancel) {}
        Button("Удалить", role: .destructive) { deleteProfile() }
      } message: { Text("Подключение «\(savedProfile?.name ?? "")» и его сохранённый ключ будут удалены.") }
  }

  private func actions(_ narrow: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if tab == 0 && narrow && !busy && message.isEmpty { status }
      HStack(spacing: 10) {
        if busy {
          ProgressView().controlSize(.regular)
          Text("Запрос к API…")
          Spacer()
          Button("Остановить") { request?.cancel() }.actionStyle()
        } else {
          if (tab != 0 || !narrow) && message.isEmpty { status }
          Spacer(minLength: 0)
          if edits.changed(tab) {
            Button("Отменить") {
              if edits.confirmDiscard(tab) { edits.revert(tab); message = "" }
            }.actionStyle()
          }
          if tab == 0 {
            Button("Проверить") { check() }.actionStyle().disabled(invalid != nil)
              .help("Отправить короткий тест без данных встречи")
          }
          Button("Сохранить") {
            perform(["Подключение сохранено", "Промпт сохранён", "Словарь сохранён"][tab]) {
              try edits.save(tab)
            }
          }.actionStyle(.accentColor).keyboardShortcut("s", modifiers: .command)
            .disabled(!edits.changed(tab) || invalid != nil || !store.error.isEmpty)
        }
      }
    }
  }

  @ViewBuilder private var status: some View {
    if let invalid { Text(invalid).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    else if edits.changed(tab) { Text("Не сохранено").foregroundStyle(.secondary) }
    else if tab == 1 && prompt.builtIn { Text("Встроенный промпт").foregroundStyle(.secondary) }
    else { Label("Изменений нет", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
  }

  private func perform(_ success: String, _ action: () throws -> Void) {
    do { try action(); message = success; failure = false }
    catch { message = error.localizedDescription; failure = true }
  }

  @MainActor private func loadCatalogue() async {
    let id = edits.catalogueID
    let config = profile, password = edits.secret
    let isDraft = savedProfile?.address != config.address || !password.isEmpty
    loadedID = nil
    catalogue = []
    if isDraft { try? await Task.sleep(for: .milliseconds(600)) }
    guard !Task.isCancelled, edits.catalogueID == id else { return }
    let items = (try? await LanguageAPI.catalogue(for: config, key: password)) ?? []
    guard !Task.isCancelled, edits.catalogueID == id else { return }
    catalogue = items
    loadedID = id
  }

  private func check() {
    message = ""
    let config = profile, password = edits.secret
    request = Task {
      defer { request = nil }
      do {
        let response = try await LanguageAPI.call(config,
          request: LanguageRequest(system: "Ответь одним словом.", input: "Напиши ОК."), key: password)
        guard !Task.isCancelled else { return }
        message = "Подключение работает · " + response.model
        failure = false
      } catch {
        if !Task.isCancelled { failure = true; message = error.localizedDescription }
      }
    }
  }

  private func deleteProfile() {
    guard lib.profiles.count > 1, let current = savedProfile else { return }
    perform("Подключение удалено") {
      if current.token { try current.forget() }
      try store.update { data in
        data.profiles.removeAll { $0.id == current.id }
        if data.primary == current.id { data.primary = data.profiles.first?.id }
      }
      edits.load(lib.preferred)
    }
  }

  private func selection<Content: View>(_ title: String, @ViewBuilder menu: () -> Content) -> some View {
    Menu(content: menu) {
      HStack(spacing: 8) {
        Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.down").font(.body.weight(.medium)).foregroundStyle(.secondary)
      }.padding(.horizontal, 13).frame(minHeight: 36)
        .background(.primary.opacity(0.07), in: Capsule()).contentShape(Capsule())
    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).help(title)
  }

  private func field(_ label: String, _ hint: String, _ value: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.headline)
      TextField(hint, text: value).textFieldStyle(.roundedBorder).font(.system(size: 14)).accessibilityLabel(label)
    }
  }

  private var connection: some View {
    Group {
      HStack {
        selection(profile.name.isEmpty ? "Подключение" : profile.name) {
          ForEach(lib.profiles) { item in
            Button(item.name + (lib.preferred.id == item.id ? " · по умолчанию" : "")) {
              if edits.confirmDiscard(tab) { edits.load(item); message = "" }
            }
          }
        }
        Spacer(minLength: 0)
        Button {
          guard edits.confirmDiscard(tab) else { return }
          edits.load(lib.preferred)
          edits.profile = LanguageProfile(name: "Новое подключение")
          edits.primary = lib.preferred.model.isEmpty
          message = ""
        } label: { Label("Добавить", systemImage: "plus") }.actionStyle().fixedSize()
      }
      VStack(alignment: .leading, spacing: 14) {
        field("Название подключения", "Например, Рабочий сервер", $edits.profile.name)
        VStack(alignment: .leading, spacing: 6) {
          field("Адрес API", "https://example.org/v1", $edits.profile.address)
          Text("Базовый адрес OpenAI-совместимого сервера. Путь /chat/completions добавляется автоматически.")
            .foregroundStyle(.secondary)
        }
        Divider()
        SettingSwitch(title: "Использовать ключ API", isOn: $edits.profile.token)
        if profile.token {
          SecureField(savedProfile?.token == true && savedProfile?.address == profile.address
                      ? "Оставьте пустым, чтобы использовать сохранённый ключ" : "Введите ключ API",
                      text: $edits.secret)
            .textFieldStyle(.roundedBorder).accessibilityLabel("Ключ API")
          Text("Ключ хранится в Связке ключей для этого адреса.").foregroundStyle(.secondary)
        }
      }.padding(18).settingsPanel()
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Модель").font(.headline)
          Spacer()
          if loading { ProgressView().controlSize(.small) }
          Button("Обновить список") { edits.refreshCatalogue() }.actionStyle()
            .disabled(loading || profile.address.isEmpty)
        }
        Picker("Модель", selection: Binding(
          get: { selectedModel?.id ?? "" },
          set: { id in
            if models.contains(where: { $0.id == id }) { edits.profile.model = id }
          })) {
          if selectedModel == nil {
            Text(loading ? "Загрузка…" : models.isEmpty ? "Нет моделей" : "Выберите модель").tag("")
          }
          ForEach(models) { model in Text(verbatim: model.id).tag(model.id) }
        }.labelsHidden().pickerStyle(.menu).disabled(models.isEmpty)
          .frame(maxWidth: .infinity, alignment: .leading).help(selectedModel?.id ?? "Модель")
        if !loading && models.isEmpty {
          Label("Список моделей недоступен. Проверьте адрес API и ключ, затем обновите список.",
                systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        } else if let selected = selectedModel {
          if let context = selected.context {
            Text("Контекст модели · \(context.formatted()) токенов").foregroundStyle(.secondary)
          } else {
            Text("API не указал размер контекста.").foregroundStyle(.secondary)
          }
        } else if !loading && !profile.model.isEmpty {
          Text("Модели «\(profile.model)» нет в списке. Выберите другую модель.").foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        Text("Проверка отправит модели короткий запрос без данных встречи.").foregroundStyle(.secondary)
        if profile.id != lib.preferred.id {
          Divider()
          SettingSwitch(title: "Использовать по умолчанию", isOn: $edits.primary)
        } else if lib.profiles.count > 1 {
          Label("Подключение по умолчанию", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
      }.padding(18).settingsPanel()
      timeoutSetting.padding(.horizontal, 18).padding(.vertical, 12).settingsPanel()
      if lib.profiles.count > 1 && savedProfile != nil {
        Button("Удалить подключение…", role: .destructive) { deleting = true }
          .buttonStyle(.bordered).disabled(edits.changed(tab))
      }
    }
  }

  private var timeoutSetting: some View {
    HStack(spacing: 8) {
      Text("Ожидание ответа").fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Button { edits.profile.timeout = max(30, profile.timeout - 30) } label: {
        Image(systemName: "minus")
      }.actionStyle(icon: true).disabled(profile.timeout <= 30)
        .accessibilityLabel("Уменьшить время ожидания")
      Menu {
        ForEach([30, 60, 120, 180, 300, 600, 900, 1800], id: \.self) { n in
          Button("\(n.formatted()) с") { edits.profile.timeout = n }
        }
      } label: {
        Text("\(profile.timeout.formatted()) с").monospacedDigit()
      }.fixedSize().accessibilityLabel("Ожидание ответа")
      Button { edits.profile.timeout = min(1800, profile.timeout + 30) } label: {
        Image(systemName: "plus")
      }.actionStyle(icon: true).disabled(profile.timeout >= 1800)
        .accessibilityLabel("Увеличить время ожидания")
    }
  }

  @ViewBuilder private var promptActions: some View {
    Button {
      guard edits.confirmDiscard(tab) else { return }
      edits.revert(tab)
      edits.prompt = LanguagePrompt(name: "", body: "")
      message = ""
    } label: { Label("Новый", systemImage: "plus") }
    Button {
      edits.prompt.id = UUID()
      edits.prompt.name += " · копия"
      edits.prompt.builtIn = false
      edits.prompt.archived = false
      edits.prompt.revision = 1
      message = ""
    } label: { Label("Создать копию", systemImage: "doc.on.doc") }
  }

  @ViewBuilder private func libraryHeader(_ narrow: Bool) -> some View {
    if tab == 1 {
      HStack(spacing: 10) {
        selection(prompt.name.isEmpty ? "Новый промпт" : prompt.name) {
          ForEach(lib.prompts) { p in
            Button(p.name + (p.archived ? " · архив" : "")) {
              if edits.confirmDiscard(tab) { edits.load(p); message = "" }
            }
          }
        }
        Spacer(minLength: 0)
        if narrow {
          Menu("Действия") { promptActions }.fixedSize()
        } else {
          HStack { promptActions }.actionStyle().fixedSize()
        }
      }
    } else {
      HStack {
        selection(dict.name.isEmpty ? "Новый словарь" : dict.name) {
          ForEach(lib.dictionaries) { item in
            Button(item.name) { if edits.confirmDiscard(tab) { edits.load(item); message = "" } }
          }
        }
        Spacer(minLength: 0)
        Button {
          guard edits.confirmDiscard(tab) else { return }
          edits.revert(tab)
          edits.dict = LanguageDictionary(name: "", entries: [])
          edits.csv = ""
          message = ""
        } label: { Label("Новый", systemImage: "plus") }.actionStyle().fixedSize()
      }
    }
  }

  @ViewBuilder private var parameters: some View {
    if tab == 1 {
      VStack(alignment: .leading, spacing: 14) {
        if prompt.builtIn {
          Label("Встроенный промпт", systemImage: "lock").font(.headline)
          Text(prompt.normalize ? "Нормализация" : prompt.markdown ? "Документ Markdown" : "Документ TXT")
        } else {
          field("Название промпта", "Например, План встречи", $edits.prompt.name)
          VStack(alignment: .leading, spacing: 6) {
            Text("Назначение").font(.headline)
            Picker("Назначение", selection: $edits.prompt.normalize) {
              Text("Документ").tag(false)
              Text("Нормализация").tag(true)
            }.labelsHidden().pickerStyle(.menu)
          }
          if !prompt.normalize {
            VStack(alignment: .leading, spacing: 6) {
              Text("Формат документа").font(.headline)
              Picker("Формат", selection: $edits.prompt.markdown) {
                Text("Markdown").tag(true)
                Text("TXT").tag(false)
              }.labelsHidden().pickerStyle(.segmented)
            }
          }
        }
        Divider()
        Text("Словари для этого промпта").font(.headline)
        if lib.dictionaries.isEmpty {
          Text("Добавьте термины в разделе «Словари».").foregroundStyle(.secondary)
        }
        DictionaryChecks(items: lib.dictionaries, ids: $edits.prompt.dictionaries)
        let history = lib.history.filter { $0.id == prompt.id }
        if !history.isEmpty || !prompt.builtIn {
          Divider()
          HStack {
            if !history.isEmpty {
              Menu("Версия \(prompt.revision)") {
                ForEach(history.reversed(), id: \.revision) { p in
                  Button("Восстановить v\(p.revision)") {
                    if edits.confirmDiscard(tab) { edits.prompt = p; message = "" }
                  }
                }
              }.fixedSize()
              Spacer(minLength: 0)
            }
            if !prompt.builtIn { Toggle("В архиве", isOn: $edits.prompt.archived).toggleStyle(.checkbox) }
          }
        }
      }
    } else {
      field("Название словаря", "Например, Названия сервисов", $edits.dict.name)
      SettingSwitch(title: "Использовать при нормализации", isOn: $edits.dict.normal)
      Divider()
      Text("Как заполнять").font(.headline)
      Text("Один термин на строку. Разделяйте написание, варианты и пояснение точкой с запятой. Между вариантами ставьте |.")
        .foregroundStyle(.secondary)
      let used = lib.prompts.filter { $0.dictionaries.contains(dict.id) }.map(\.name)
      if !used.isEmpty { Text("Используется в промптах · " + used.joined(separator: ", ")).foregroundStyle(.secondary) }
      HStack {
        Button("Импорт…") { importTerms() }.actionStyle()
        Menu("Экспорт") {
          ForEach(["json", "csv"], id: \.self) { ext in
            Button(ext.uppercased()) { exportTerms(ext) }
          }
        }.fixedSize().disabled(edits.csv.isEmpty)
      }
    }
  }

  private func textArea(height: CGFloat?) -> some View {
    let isPrompt = tab == 1
    let label = isPrompt ? "Инструкция" : "Термины"
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(label).font(.title3.bold())
        Spacer()
        Button {
          edits.expanded.toggle()
        } label: {
          Label(edits.expanded ? "Свернуть" : "Развернуть", systemImage: edits.expanded
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }.actionStyle().fixedSize().keyboardShortcut(edits.expanded ? .cancelAction : nil)
      }
      Group {
        if isPrompt && prompt.builtIn {
          ScrollView {
            Text(verbatim: prompt.body).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          TextEditor(text: isPrompt ? $edits.prompt.body : $edits.csv)
            .scrollContentBackground(.hidden).accessibilityLabel(label)
            .overlay(alignment: .topLeading) {
              if isPrompt ? prompt.body.isEmpty : edits.csv.isEmpty {
                Text(isPrompt ? "Опишите задачу и желаемый результат…" : "Введите термины или импортируйте файл…")
                  .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
              }
            }
        }
      }.font(isPrompt ? .system(size: 15) : .system(size: 14, design: .monospaced)).lineSpacing(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14).frame(height: height).settingsPanel()
      if isPrompt {
        Text(prompt.builtIn ? "Для редактирования создайте копию промпта." :
          "Реплики, метки участников и время добавляются автоматически.").foregroundStyle(.secondary)
      } else {
        Text(verbatim: "Пример строки   Jitsi Meet;джитси мит|джит си мит;видеосвязь")
          .font(.system(size: 13, design: .monospaced)).textSelection(.enabled).foregroundStyle(.secondary)
      }
    }
  }

  private func importTerms() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json, .commaSeparatedText, .plainText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let content: String
      if url.pathExtension.lowercased() == "json" {
        let entries = try JSONDecoder().decode([LanguageTerm].self, from: Data(contentsOf: url))
        content = entries.map(\.row).joined(separator: "\n")
      } else { content = try String(contentsOf: url, encoding: .utf8) }
      if !edits.csv.isEmpty {
        let alert = NSAlert()
        alert.messageText = "Как добавить термины из файла?"
        alert.informativeText = "В редакторе уже есть термины. Словарь изменится после сохранения."
        alert.addButton(withTitle: "Добавить в конец")
        alert.addButton(withTitle: "Заменить")
        alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: edits.csv += "\n" + content
        case .alertSecondButtonReturn: edits.csv = content
        default: return
        }
      } else { edits.csv = content }
      failure = false
      message = ""
    } catch { failure = true; message = error.localizedDescription }
  }

  private func exportTerms(_ ext: String) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = dict.name + "." + ext
    guard panel.runModal() == .OK, let url = panel.url else { return }
    perform("Словарь экспортирован") {
      let entries = try LanguageDictionary.parse(edits.csv)
      let data = try ext == "json" ? JSONEncoder().encode(entries) : Data(edits.csv.utf8)
      try data.write(to: url, options: .atomic)
    }
  }
}
