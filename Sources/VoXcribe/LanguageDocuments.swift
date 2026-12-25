import SwiftUI
import MarkdownUI

struct LanguageDetails: View {
  let origin: LanguageOrigin
  var body: some View {
    VStack(alignment:.leading,spacing:8) {
      Text(origin.date.formatted(date:.long,time:.standard)+" · "+TimeZone.current.identifier)
      Text("Версия · "+URL(fileURLWithPath:origin.source).lastPathComponent).help(origin.source)
      Text("API · "+origin.profile.address)
      Text("Модель · "+origin.profile.model)
      if !origin.returned.isEmpty { Text("Ответ · "+origin.returned.joined(separator:", ")) }
      Text(origin.contextSummary + " · \(Int(origin.elapsed)) с · VoXcribe \(origin.version)")
      if let tokens = origin.tokens { Text("Токенов · \(tokens)") }
      if !origin.prompt.normalize { Text("Транскрипция · " + origin.inputSummary) }
      if origin.includesPeople {
        Text(origin.anonymous ? "Имена в метках заменены" : "Исходные имена в метках")
      }
      DisclosureGroup(origin.title) {
        Text(verbatim:origin.instructions.isEmpty ? origin.prompt.body : origin.instructions.joined(separator:"\n\n"))
          .frame(maxWidth:.infinity,alignment:.leading)
      }
      if let summary = origin.mergedSummary {
        DisclosureGroup(summary) {
          Text(origin.glossaries.map { "\($0.name) · v\($0.revision)" }.joined(separator: ", "))
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(verbatim: origin.glossaries.flatMap(\.entries).map(\.row).sorted().joined(separator: "\n"))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else if let dictionary = origin.glossaries.first {
        DisclosureGroup("\(dictionary.name) · v\(dictionary.revision) · \(dictionary.entries.count)") {
          Text(verbatim:dictionary.csv).frame(maxWidth:.infinity,alignment:.leading)
        }
      }
    }.textSelection(.enabled).font(.callout)
  }
}

struct LanguageVersions: View {
  @ObservedObject var job: Transcription
  let media: Media
  @ViewState private var drafts = [LanguageDraft]()
  @AppStorage("chatEmphasis") private var emphasis = "Слово"
  var body: some View {
    HStack(spacing:8) {
      Menu {
        ForEach(job.files.versions(media.url).reversed(),id:\.self) { url in
          Button { job.selectVersion(url) } label: {
            if url == job.resultURL { Label(url.lastPathComponent,systemImage:"checkmark") }
            else { Text(url.lastPathComponent) }
          }
        }
      } label: {
        Text(job.resultURL?.lastPathComponent ?? "Версии").truncationMode(.middle).lineLimit(1)
      }.disabled(job.modified || job.reply != nil)
      if let origin = job.languageOrigin {
        Button { job.details = origin } label: { Image(systemName:"info.circle") }
          .buttonStyle(.plain).help("Как создана версия")
      }
      if job.chat {
        Menu {
          Picker("Подсветка",selection:$emphasis) {
            ForEach(["Выкл.","Фраза","Слово"],id:\.self) { Text($0) }
          }
        } label: { Image(systemName:"highlighter") }.fixedSize().help("Подсветка в чате")
      }
      Button { job.processText(media, normalize: true) } label: {
        Label("Нормализовать…",systemImage:"sparkles")
      }.actionStyle().fixedSize()
    }.controlSize(.small)
    .task(id:[media.url.path,job.languageWork?.launch.id.uuidString ?? ""]) {
      drafts = []
      do { drafts = try LanguageDraft.list(media.url) }
      catch { job.problem = "Ошибка чтения черновиков. " + error.localizedDescription }
    }
    if !drafts.isEmpty { NormalizationShelf(job: job, drafts: drafts, media: media) }
  }
}

struct DocumentBody: View {
  let text: String
  let markdown: Bool

  var body: some View {
    Group {
      if markdown {
        Markdown(text)
          .markdownTheme(.gitHub)
          .environment(\.openURL, OpenURLAction { url in
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
          })
      } else {
        Text(verbatim: text).font(.body).lineSpacing(4)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
  }
}

struct LanguageDocuments: View {
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings
  let media: Media
  var preview = false
  private var selection: URL? {
    get { files.projectDocument }
    nonmutating set { files.projectDocument = newValue }
  }
  @ViewState private var origin: LanguageOrigin?
  @ViewState private var document: URL?
  @ViewState private var bodyText = ""
  @ViewState private var issue = ""
  @ViewState private var raw = false
  private var paths: [URL] { files.documents(media.url) }
  private var selected: URL? { selection.flatMap { paths.contains($0) ? $0 : nil } ?? paths.first }

  @ViewState private var details = false
  @ViewState private var entries = [URL: LanguageOrigin]()
  @ViewState private var refresh = 0

  var body: some View {
    MaterialSplit(title: "Документы") { close in
      ScrollView {
        LazyVStack(spacing: 8) {
          ForEach(paths, id: \.self) { path in
            let meta = entries[path]
            Button { selection = path; close() } label: {
              MaterialCard(title: meta?.prompt.name ?? name(path),
                detail: meta.map { ($0.prompt.markdown ? "Markdown" : "TXT") + " · " + $0.date.formatted(date: .abbreviated, time: .shortened) }
                  ?? "Сведения недоступны", symbol: "doc.text", color: .orange, selected: selected == path)
            }.buttonStyle(.plain)
          }
        }
      }
    } content: {
      toolbar.frame(minHeight: 34)
      if paths.isEmpty {
        ContentUnavailableView {
          Label("Нет документов", systemImage: "doc.richtext")
        } description: {
          Text(files.transcript(media.url) == nil ? "Сначала распознайте речь." : "Создайте протокол, список задач или резюме по транскрипции.")
        } actions: {
          if files.transcript(media.url) == nil {
            Button("Распознать речь…") { job.open(media.url) }.actionStyle().disabled(job.locked)
          }
        }
      } else if let origin, let document {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            if raw {
              Text(verbatim: bodyText).font(.system(.body, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            } else {
              DocumentBody(text: bodyText, markdown: origin.prompt.markdown)
              references(origin)
            }
          }.padding(6)
        }.id(document)
      }
      if !issue.isEmpty {
        Text(issue).foregroundStyle(.orange).textSelection(.enabled)
        HStack {
          if let selected {
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([selected]) }.actionStyle()
            if let path = fileURL, FileManager.default.fileExists(atPath: path.path) {
              Button("Открыть") { NSWorkspace.shared.open(path) }.actionStyle()
            }
          }
          Button("Проверить снова") { refresh += 1 }.actionStyle()
        }
      }
    }.task(id: paths.map(\.path) + [String(refresh)]) {
      let urls = paths
      let records = await Task.detached {
        var result = [URL:LanguageOrigin]()
        for url in urls { result[url] = try? LanguageOrigin.read(url) }
        return result
      }.value
      if !Task.isCancelled { entries = records }
    }.task(id: [selected?.path ?? "", String(refresh)]) {
      issue = ""; origin = nil; document = nil; raw = false; details = false
      guard let selected else { return }
      do {
        let (metadata, path, text) = try await Task.detached {
          let metadata = try LanguageOrigin.read(selected)
          let path = selected.deletingPathExtension().appendingPathExtension(metadata.prompt.markdown ? "md" : "txt")
          return (metadata, path, try String(contentsOf: path, encoding: .utf8))
        }.value
        guard !Task.isCancelled else { return }
        bodyText = text
        document = path
        origin = metadata
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
  }

  @ViewBuilder private var toolbar: some View {
    if let origin, let document {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          displayControls(origin)
          menus(origin, document)
          Spacer(minLength: 8)
          createButton()
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            displayControls(origin)
            Spacer(minLength: 8)
            createButton()
          }
          menus(origin, document)
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            displayControls(origin)
            Spacer(minLength: 0)
            createButton(icon: true)
          }
          menus(origin, document)
        }
      }
    } else {
      HStack { Spacer(); createButton() }
    }
  }

  private func displayControls(_ origin: LanguageOrigin) -> some View {
    HStack(spacing: 8) {
      if origin.prompt.markdown {
        Picker("Вид документа", selection: $raw) {
          Text("Документ").tag(false)
          Text("Markdown").tag(true)
        }.labelsHidden().pickerStyle(.segmented)
      }
      Button { details = true } label: { Label("Сведения", systemImage: "info.circle") }
        .actionStyle().workspacePopover(isPresented: $details) {
          ScrollView { LanguageDetails(origin: origin).frame(maxWidth: .infinity, alignment: .leading).padding(18) }
            .frame(width: 470, height: 390)
        }
    }.fixedSize()
  }

  private func createButton(icon: Bool = false) -> some View {
    Button { create() } label: {
      if icon { Image(systemName: "plus") }
      else { Label("Создать документ", systemImage: "plus") }
    }.actionStyle(.blue, icon: icon).fixedSize()
      .accessibilityLabel("Создать документ").help("Создать документ")
      .disabled(job.locked || files.transcript(media.url) == nil)
  }

  private func menus(_ origin: LanguageOrigin, _ document: URL) -> some View {
    HStack(spacing: 8) {
      Menu("Скопировать") {
        if origin.prompt.markdown {
          Button("С форматированием") { copy(formatted: true) }
          Button("Исходный Markdown") { copy(formatted: false) }
        }
        Button("Обычный текст") { copy(formatted: false, plain: true) }
      }
      Menu("Экспорт") {
        ForEach(["md","txt"], id: \.self) { ext in
          Button(ext.uppercased()) {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = origin.prompt.name + "." + ext
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            let value = ext == "txt" && origin.prompt.markdown ? MarkdownContent(bodyText).renderPlainText() : bodyText
            do { try Data(value.utf8).write(to: dest, options: .atomic) }
            catch { issue = error.localizedDescription }
          }
        }
      }
      Menu("Ещё") {
        Button("Открыть") { NSWorkspace.shared.open(document) }
        Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([document]) }
        Button("Повторить…") { create(origin) }.disabled(job.locked || files.transcript(media.url) == nil)
      }
    }.controlSize(.large).fixedSize()
  }

  private var fileURL: URL? {
    guard let selected, let metadata = entries[selected] else { return nil }
    return selected.deletingPathExtension().appendingPathExtension(metadata.prompt.markdown ? "md" : "txt")
  }

  private func create(_ previous: LanguageOrigin? = nil) {
    let source = previous.map { URL(fileURLWithPath: $0.source) }.flatMap { files.versions(media.url).contains($0) ? $0 : nil }
    job.processText(media, normalize: false, version: preview ? source ?? files.transcript(media.url) : nil,
                    original: previous)
  }

  private func name(_ path: URL) -> String {
    path.deletingPathExtension().deletingPathExtension().lastPathComponent
  }

  private func copy(formatted: Bool, plain: Bool = false) {
    let board = NSPasteboard.general
    board.clearContents()
    if (formatted || plain) && origin?.prompt.markdown == true {
      let content = MarkdownContent(bodyText)
      board.setString(content.renderPlainText(), forType: .string)
      if formatted { board.setString(content.renderHTML(), forType: .html) }
    } else { board.setString(bodyText, forType: .string) }
  }

  @ViewBuilder private func references(_ origin: LanguageOrigin) -> some View {
    let links = origin.references.filter { bodyText.contains("[\($0.key)]") }.sorted { $0.value < $1.value }
    if !links.isEmpty {
      Text("К репликам").font(.headline)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], alignment: .leading) {
        ForEach(links, id: \.key) { pair in
          Button("\(pair.key) · " + clockText(pair.value)) {
            if preview { files.seek(media.url, to: pair.value); return }
            let path = URL(fileURLWithPath: origin.source)
            guard let data = try? Data(contentsOf: path), LanguageLibrary.digest(data) == origin.fingerprint,
              files.versions(media.url).contains(path), !job.modified else {
              issue = "Проверьте исходную версию и сохраните изменения."; return
            }
            job.selectVersion(path, time: pair.value)
          }
        }
      }
    }
  }
}
