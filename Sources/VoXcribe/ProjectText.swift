import SwiftUI

struct ProjectText: View {
  let section: ProjectSection
  let info: ProjectSummary
  let media: Media
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings
  @ViewState private var loaded: TranscriptDocument?
  @ViewState private var issue: String?
  @ViewState private var history = false
  @ViewState private var generateAfterHistory = false
  @ViewState private var export = false
  @ViewState private var previewFocus = TranscriptFocus()
  @AppStorage("chatEmphasis") private var emphasis = "Слово"

  private var normalized: Bool { section == .normalized }
  private var paths: [URL] { normalized ? info.normalized : info.versions }
  private var path: URL? {
    let chosen = normalized ? files.normalizedPath : files.originalPath
    return chosen.flatMap { paths.contains($0) ? $0 : nil } ?? paths.first
  }
  private var original: URL? {
    files.originalPath.flatMap { info.versions.contains($0) ? $0 : nil } ?? info.versions.first
  }
  private var editable: Bool {
    job.resultURL == path && job.media?.url == media.url && job.phase == .complete && job.chat
  }
  private var focus: TranscriptFocus { editable ? files.playhead.focus : previewFocus }
  private var canNormalize: Bool { normalized && original != nil }
  private var generateTitle: String {
    canNormalize ? (paths.isEmpty ? "Нормализовать" : "Нормализовать заново…")
      : (info.versions.isEmpty ? "Распознать речь" : "Распознать заново…")
  }

  private func generate() {
    if canNormalize, let original {
      job.processText(media, normalize: true, version: original)
    } else { job.open(media.url) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if normalized && !info.drafts.isEmpty {
        NormalizationShelf(job: job, drafts: info.drafts, media: media).disabled(job.locked)
      }
      if let path {
        if let doc = editable ? job.document : loaded {
          conversation(doc, path: path)
        } else if let issue {
          Text(issue).foregroundStyle(.orange)
          Button("Версии") { history = true }.actionStyle()
        } else { ProgressView("Открываем транскрипцию…") }
      } else {
        ContentUnavailableView {
          Label(normalized ? "Нет нормализованной версии" : "Нет оригинальной транскрипции", systemImage: section.symbol)
        } description: {
          Text(canNormalize ? "Объедините фразы одного участника и исправьте текст. Оригинал сохранится." :
                "Сначала распознайте речь. Вы сможете выбрать модель и дорожки.")
        } actions: {
          Button(generateTitle, action: generate).actionStyle(.blue).disabled(job.locked)
        }
      }
    }.sheet(isPresented: $history, onDismiss: {
      guard generateAfterHistory else { return }
      generateAfterHistory = false
      generate()
    }) {
      VersionHistory(media: media, info: info, normalized: normalized, current: path,
                     files: files, job: job, title: generateTitle) {
        generateAfterHistory = true
        history = false
      }
    }
    .task(id: path) {
      issue = nil
      previewFocus.clearSelection()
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
          if !Task.isCancelled { loaded = value }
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
          if !normalized {
            Button("Нормализовать…") {
              job.processText(media, normalize: true, version: path)
            }.disabled(job.locked)
          }
          Button("Создать документ…") {
            job.processText(media, normalize: false, version: path)
          }.disabled(job.locked)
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
      if let version = info.versionDetails[path] {
        Text(section.rawValue + " · " + version.date.formatted(date: .abbreviated, time: .standard) + " · " + version.model)
          .font(.callout).foregroundStyle(.secondary).lineLimit(2).help(path.lastPathComponent)
      }
      if editable && (job.hasChanges || job.review || job.modified) {
        ViewThatFits(in: .horizontal) {
          ChangesPanel(job: job, width: 680).frame(minWidth: 620)
          ChangesPanel(job: job, width: 390)
        }
      }
      ZStack(alignment: .bottom) {
        TranscriptChat(doc: doc, media: media, job: job, files: files, focus: focus, previewPath: editable ? nil : path,
                       normalized: normalized, messagesOnly: true).id(path)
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
  let normalized: Bool
  let current: URL?
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  let title: String
  let generate: () -> Void
  @Environment(\.dismiss) private var dismiss
  @ViewState private var errorText: String?
  private var paths: [URL] { normalized ? info.normalized : info.versions }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(normalized ? "Нормализованная" : "Оригинальная").font(.title2.bold())
        Spacer()
        Button("Готово") { dismiss() }.actionStyle().keyboardShortcut(.cancelAction)
      }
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
                Text(url.lastPathComponent).lineLimit(2).textSelection(.enabled)
                if let source = version.base {
                  Text("Основа · " + URL(fileURLWithPath: source).lastPathComponent).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                  Button("Смотреть") {
                    guard job.applyReply() else { return }
                    files.rememberVersion(url, normalized: normalized)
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
      if let errorText { Text(errorText).foregroundStyle(.orange) }
      Button(title, action: generate).actionStyle(.blue).disabled(job.locked)
    }.padding(22).workspaceDialog(minimumWidth: 550)
  }
}
