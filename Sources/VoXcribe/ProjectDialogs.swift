import SwiftUI

struct ProjectRenameSheet: View {
  let clip: Clip
  @ObservedObject var files: Recordings
  let job: Transcription
  @ViewState private var title = ""
  @ViewState private var issue: String?
  @FocusState private var focus: Bool
  private var empty: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private func rename() {
    guard !empty else { return }
    do {
      try files.rename(clip.id, to: title, job: job)
      files.renaming = nil
    } catch { issue = error.localizedDescription }
  }

  var body: some View {
    VStack(alignment:.leading,spacing:16) {
      Label("Переименовать проект",systemImage:"pencil").font(.title2.bold())
      // A lineLimit of 1 flattens pasted newlines before we can recognize duplicate lines.
      TextField("Название проекта", text: $title, axis: .horizontal)
        .focused($focus).textFieldStyle(.roundedBorder).controlSize(.large)
        .onChange(of: title) { _, value in
          let singleLine = ProjectFolder.singleLineTitle(value)
          if singleLine != value { title = singleLine }
        }.onSubmit(rename)
      Text("Имена файлов сохранятся. Если проект занят, папка сменит название после завершения работы.")
        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      if let issue { Text(issue).foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("Отмена") { files.renaming = nil }.actionStyle().keyboardShortcut(.cancelAction)
        Button("Переименовать", action: rename)
          .actionStyle(.blue).keyboardShortcut(.defaultAction).disabled(empty)
      }
    }.padding(22).workspaceDialog(minimumWidth:390,preferredHeight:260)
      .onAppear { title = ProjectFolder.singleLineTitle(clip.name); focus = true }
  }
}

struct MigrationSheet: View {
  @ObservedObject var files: Recordings
  let job: Transcription
  let folder: URL
  @ViewState private var items = [ProjectMigration]()
  @ViewState private var selected = Set<URL>()
  @ViewState private var issues = [String]()
  @ViewState private var status = ""
  @ViewState private var work: Task<Void,Never>?
  @ViewState private var finished = 0
  @ViewState private var free: Int64?
  @ViewState private var archive = true
  @ViewState private var drafts = 0
  private var chosen: [ProjectMigration] { items.filter { selected.contains($0.id) } }
  private var total: Int64 { chosen.reduce(0) { $0 + $1.bytes + (archive ? $1.documentBytes : 0) } }
  private var busy: Bool { work != nil }
  var body: some View {
    VStack(alignment:.leading,spacing:12) {
      Label("Перенос проектов в папки",systemImage:"folder.badge.plus").font(.title2.bold())
      Text("Для каждой записи создадим отдельную папку. Скопируем звук, видео и версии текста. Исходники останутся на месте.")
        .fixedSize(horizontal:false,vertical:true)
      Label(folder.path,systemImage:"folder").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
      HStack {
        Button("Выбрать все") { selected = Set(items.map(\.id)) }.actionStyle()
        Button("Снять выбор") { selected = [] }.actionStyle()
        Spacer()
        Text("\(chosen.count) из \(items.count) · \(bytesText(total))")
      }.disabled(busy)
      Divider()
      ScrollView {
        VStack(alignment:.leading,spacing:10) {
          if let free { Text("Свободно на диске · " + bytesText(free)).foregroundStyle(.secondary) }
          if drafts > 0 {
            Text("Черновиков прежней обработки — \(drafts). Они останутся в прежнем хранилище. Для завершения проверки понадобится предыдущая версия приложения.")
              .foregroundStyle(.orange)
          }
          if items.contains(where:{ !$0.documents.isEmpty }) {
            Toggle("Скопировать прежние документы в отдельный архив рядом с проектами",isOn:$archive)
              .toggleStyle(.checkbox).disabled(busy)
          }
          ForEach(Array(issues.enumerated()),id:\.offset) { _, message in
            Label(message,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
              .fixedSize(horizontal:false,vertical:true)
          }
          ForEach(items) { item in
            Toggle(isOn: Binding(get:{selected.contains(item.id)},set:{ on in
              if on { selected.insert(item.id) } else { selected.remove(item.id) }
            })) {
              VStack(alignment:.leading,spacing:5) {
                Text(item.id.lastPathComponent).font(.headline).lineLimit(2)
                Text("Видео · \(item.assets.filter { $0.id.pathExtension == "mp4" }.count)   Тексты · \(item.versions.filter { $0.id.pathExtension == "txt" }.count)   \(bytesText(item.bytes))")
                  .foregroundStyle(.secondary)
                Text(item.id.deletingLastPathComponent().path).font(.callout).foregroundStyle(.secondary)
                  .lineLimit(1).truncationMode(.middle)
              }.frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.checkbox).disabled(busy).padding(12)
              .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
          }
        }.padding(.trailing,8)
      }
      Divider()
      if !status.isEmpty { Text(status).lineLimit(2) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button(busy ? "Остановить" : (finished > 0 ? "Готово" : "Позже")) {
          if let work { work.cancel() } else { files.migrationSheet = false }
        }.actionStyle().keyboardShortcut(.cancelAction)
        Button("Перенести выбранные") { start() }.actionStyle(.blue)
          .disabled(busy || selected.isEmpty || (free.map { total > $0 } ?? false))
      }
    }.padding(20).workspaceDialog(minimumWidth:540).interactiveDismissDisabled(busy)
      .onAppear { inspect() }
  }

  private func inspect() {
    free = try? folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    let old = URL.applicationSupportDirectory.appending(path:"VoXcribe/Language")
    let contents = FileManager.default.enumerator(at:old,includingPropertiesForKeys:nil)
    while let url = contents?.nextObject() as? URL {
      if url.pathExtension == "draft" || (url.path.contains("/Reviews/") && url.pathExtension == "json") { drafts += 1 }
    }
    for clip in files.legacy {
      do { items.append(try files.inspectLegacy(clip)) }
      catch { issues.append(clip.name + " — " + error.localizedDescription) }
    }
    if let first = items.first(where:{ $0.id == files.migrationTarget }) ?? items.first { selected.insert(first.id) }
    status = items.isEmpty ? "Нет проектов, готовых к переносу." : "Для проверки выбрана одна запись. Вернуться к переносу можно через меню «Файл»."
  }

  private func start() {
    let planned = chosen
    files.migrating = true
    work = Task {
      defer {
        files.migrating = false
        work = nil
        status = "Перенесено проектов · \(finished). Оригиналы сохранены."
      }
      for (i,item) in planned.enumerated() {
        if Task.isCancelled { break }
        do {
          guard files.readyToMove(item.id,job:job) else { throw Failure("Проект занят. Повторите позже.") }
          status = "\(i+1) из \(planned.count) · \(item.id.lastPathComponent)"
          let project = try await item.run(in:folder,archive:archive)
          guard files.readyToMove(item.id,job:job), files.legacy.contains(where:{ $0.id == item.id }) else {
            throw Failure("Запись занята. Повторите перенос для подключения сохранённой копии.")
          }
          files.finishMigration(project,source:item.id,job:job)
          items.removeAll { $0.id == item.id }
          selected.remove(item.id)
          finished += 1
        } catch {
          if !Task.isCancelled { issues.append(item.id.lastPathComponent + " — " + error.localizedDescription) }
        }
      }
    }
  }
}
