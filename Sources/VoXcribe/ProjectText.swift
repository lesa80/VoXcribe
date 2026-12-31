import SwiftUI

struct ProjectText: View {
  let info: ProjectSummary
  let media: Media
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings
  @ViewState private var loaded: (path: URL, document: TranscriptDocument)?
  @ViewState private var issue: String?
  @ViewState private var history = false
  @ViewState private var generateAfterHistory = false
  @ViewState private var export = false
  @ViewState private var previewFocus = TranscriptFocus()
  @AppStorage("chatEmphasis") private var emphasis = "Слово"

  private var paths: [URL] { info.versions }
  private var path: URL? {
    let chosen = files.originalPath ?? files.transcript(media.url)
    return chosen.flatMap { paths.contains($0) ? $0 : nil } ?? paths.first
  }
  private var editable: Bool {
    job.resultURL == path && job.media?.url == media.url && job.phase == .complete && job.chat
  }
  private var focus: TranscriptFocus { editable ? files.playhead.focus : previewFocus }
  private var generateTitle: String {
    paths.isEmpty ? "Распознать речь" : "Распознать заново…"
  }

  private func generate() {
    job.open(media.url)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let path {
        if let doc = editable ? job.document : (loaded?.path == path ? loaded?.document : nil) {
          conversation(doc, path: path)
        } else if let issue {
          Text(issue).foregroundStyle(.orange)
          Button("Версии") { history = true }.actionStyle()
        } else { ProgressView("Открываем транскрипцию…") }
      } else {
        ContentUnavailableView {
          Label("Нет транскрипции", systemImage: ProjectSection.chat.symbol)
        } description: {
          Text("Распознайте речь, выбрав модель и дорожки.")
        } actions: {
          Button(generateTitle, action: generate).actionStyle(.blue).disabled(job.locked)
        }
      }
    }.sheet(isPresented: $history, onDismiss: {
      guard generateAfterHistory else { return }
      generateAfterHistory = false
      generate()
    }) {
      VersionHistory(media: media, info: info, current: path,
                     files: files, job: job, title: generateTitle) {
        generateAfterHistory = true
        history = false
      }
    }
    .task(id: path) {
      issue = nil
      previewFocus = TranscriptFocus()
      loaded = nil
      guard let path else { return }
      let labels = info.tracks, duration = media.duration
      do {
        let (text, archive) = try await Task.detached(priority: .userInitiated) {
          let text = try String(contentsOf: path, encoding: .utf8)
          return (text, TranscriptArchive.read(path, text: text, duration: duration))
        }.value
        guard !Task.isCancelled else { return }
        job.prepareProjectText(media, path: path, archive: archive, saved: text)
        if !editable {
          let value = await Task.detached {
            TranscriptDocument(archive: archive, text: text, labels: labels, review: false)
          }.value
          if !Task.isCancelled { loaded = (path, value) }
        }
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
  }

  private func conversation(_ doc: TranscriptDocument, path: URL) -> some View {
    MaterialSplit(title: "Дорожки") { close in
      VoiceList(doc: doc, media: media, files: files, focus: focus,
                editing: editable && job.reply != nil, onJump: close)
    } content: {
      HStack(spacing: 8) {
        Button { history = true } label: {
          Label("Версии · \(paths.count)", systemImage: "clock.arrow.circlepath")
        }.actionStyle().fixedSize()
        Spacer(minLength: 0)
        Menu {
          Button(generateTitle, action: generate).disabled(job.locked)
          Divider()
          Picker("Подсветка", selection: $emphasis) {
            ForEach(["Выкл.", "Фраза", "Слово"], id: \.self) { Text($0) }
          }
          Button("Редактор текста…") {
            job.open(media.url, existing: true, asChat: false, version: path, keepPlayback: true)
          }.disabled(job.locked)
          Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
        } label: { Label("Действия", systemImage: "ellipsis.circle") }
        .menuStyle(.button).menuIndicator(.hidden).actionStyle()
        Button { export = true } label: { Label("Экспорт", systemImage: "square.and.arrow.up") }
          .actionStyle(.blue).fixedSize().disabled(job.reply != nil)
      }.frame(minHeight: 34)
      TranscriptVersionPicker(paths: paths, current: path, title: { url in
        info.versionDetails[url]?.displayTitle ?? url.lastPathComponent
      }) { url in
        guard job.applyReply() else { return }
        files.rememberVersion(url)
      }
      if editable && (job.hasChanges || job.review || job.modified) {
        ViewThatFits(in: .horizontal) {
          ChangesPanel(job: job, width: 680).frame(minWidth: 620)
          ChangesPanel(job: job, width: 390)
        }
      }
      ZStack(alignment: .bottom) {
        TranscriptChat(doc: doc, media: media, job: job, files: files, focus: focus, previewPath: editable ? nil : path,
                       messagesOnly: true).id(path)
        FollowButton(focus: focus)
        if !editable {
          ReadingClock(doc: doc, url: media.url, focus: previewFocus, clock: files.playhead)
        }
      }
    }.sheet(isPresented: $export) {
      ExportTranscriptSheet(doc: doc, media: media, path: path, versions: files.versions(media.url))
    }
  }
}

private struct ReadingClock: View {
  let doc: TranscriptDocument
  let url: URL
  let focus: TranscriptFocus
  @ObservedObject var clock: TranscriptPlayhead
  var body: some View {
    Color.clear.allowsHitTesting(false).onChange(of: clock.hasPosition(url) ? clock.position(url) : nil, initial: true) { _, time in
      focus.update(time.map { doc.active(at: $0) } ?? [], at: time)
    }
  }
}

private struct VersionHistory: View {
  let media: Media
  let info: ProjectSummary
  let current: URL?
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  let title: String
  let generate: () -> Void
  @Environment(\.dismiss) private var dismiss
  @ViewState private var errorText: String?
  @ViewState private var comparison: [URL] = []
  private var paths: [URL] { info.versions }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        if comparison.count == 2 {
          Button { comparison = [] } label: { Label("Версии", systemImage: "chevron.left") }.actionStyle()
          Text("Сравнение сохранённых текстов").font(.headline)
        } else {
          Text("Версии транскрипции").font(.title2.bold())
        }
        Spacer()
        if comparison.isEmpty && paths.count > 1 {
          Button {
            let first = current ?? paths[0]
            if let second = paths.first(where: { $0 != first }) { comparison = [first, second] }
          } label: { Label("Сравнить", systemImage: "rectangle.split.2x1") }.actionStyle()
        }
        Button("Готово") { dismiss() }.actionStyle().keyboardShortcut(.cancelAction)
      }
      if comparison.count == 2 {
        HStack(spacing: 14) {
          comparisonColumn(0)
          Divider()
          comparisonColumn(1)
        }
      } else {
        versionList
        if let errorText { Text(errorText).foregroundStyle(.orange) }
        Button(title, action: generate).actionStyle(.blue).disabled(job.locked)
      }
    }.padding(22).workspaceDialog(minimumWidth: 550)
  }

  private func comparisonColumn(_ index: Int) -> some View {
    let url = comparison[index]
    return VStack(alignment: .leading, spacing: 10) {
      Picker(index == 0 ? "Слева" : "Справа", selection: Binding(
        get: { url }, set: { value in
          if comparison[1 - index] == value { comparison.swapAt(0, 1) }
          else { comparison[index] = value }
        }
      )) {
        ForEach(paths, id: \.self) { path in
          if let version = info.versionDetails[path] {
            Text(version.model + " · " + version.date.formatted(date: .abbreviated, time: .standard))
              .tag(path)
          }
        }
      }.labelsHidden().frame(maxWidth: .infinity)
      if let detail = info.versionDetails[url] {
        Text(detail.description).font(.callout).foregroundStyle(.secondary)
      }
      SavedTranscriptPreview(url: url).id(url)
    }.frame(maxWidth: .infinity)
  }

  private var versionList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        ForEach(paths, id: \.self) { url in
          if let version = info.versionDetails[url] {
            VStack(alignment: .leading, spacing: 7) {
              HStack {
                Text(version.date.formatted(date: .abbreviated, time: .standard)).font(.headline)
                if current == url { Label("Открыта", systemImage: "checkmark").foregroundStyle(.blue) }
                Spacer()
                if files.transcript(media.url) == url { Text("По умолчанию").foregroundStyle(.secondary) }
              }
              Text(version.description).foregroundStyle(.secondary)
              if job.pendingEdits(for: url) {
                Label("Есть несохранённые правки", systemImage: "pencil").foregroundStyle(.orange)
              }
              if files.projects[media.url] == nil {
                Text(url.lastPathComponent).lineLimit(2).textSelection(.enabled)
              }
              if let source = version.base, let parent = info.versionDetails[URL(fileURLWithPath:source)] {
                Text("Основа · " + parent.date.formatted(date:.abbreviated,time:.standard)).font(.callout).foregroundStyle(.secondary)
              }
              HStack {
                Button("Смотреть") {
                  guard job.applyReply() else { return }
                  files.rememberVersion(url)
                  dismiss()
                }.actionStyle().disabled(current == url)
                Button("По умолчанию") { files.noteText(url, for: media.url) }.actionStyle()
                  .disabled(files.transcript(media.url) == url)
                Spacer()
                Button("Удалить…", role: .destructive) {
                  do {
                    if try files.removeVersion(url, for: media.url, job: job, info: info) { dismiss() }
                  } catch { errorText = error.localizedDescription }
                }.actionStyle()
              }
            }.padding(14).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
          }
        }
      }
    }
  }
}

private struct SavedTranscriptPreview: View {
  let url: URL
  @ViewState private var paragraphs: [String]?
  @ViewState private var failure: String?

  var body: some View {
    ScrollView {
      if let paragraphs {
        LazyVStack(alignment: .leading, spacing: 12) {
          ForEach(paragraphs.indices, id: \.self) { i in
            Text(verbatim: paragraphs[i]).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      } else if let failure {
        Text(failure).foregroundStyle(.orange)
      } else { ProgressView() }
    }.task(id: url) {
      do {
        let text = try await Task.detached(priority: .userInitiated) { [url] in
          try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n\n")
        }.value
        if !Task.isCancelled { paragraphs = text }
      } catch { failure = error.localizedDescription }
    }
  }
}
