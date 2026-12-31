import SwiftUI
import UniformTypeIdentifiers

struct ExportTranscriptSheet: View {
  let doc: TranscriptDocument
  let media: Media
  let path: URL
  let versions: [URL]
  @Environment(\.dismiss) private var dismiss
  @ViewState private var options = TranscriptExport.lastExport()
  @ViewState private var issue: String?
  private var labels: [String] {
    media.tracks.map { MeetingLabel.isParticipant($0.label) ? "Дорожка \($0.id+1)" : media.label(for: $0) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("Экспорт транскрипции").font(.title.bold())
      Text(path.lastPathComponent).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
      Picker("Формат", selection: $options.format) {
        ForEach(TranscriptExport.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      TranscriptFields(options: $options)
      Text("Начало файла").font(.headline)
      ScrollView {
        Text(verbatim: (try? options.render(doc, labels: labels, limit: 5)) ?? "Нет доступных интервалов для субтитров.")
          .font(.system(size: 14)).lineSpacing(4).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
      if let issue { Text(issue).foregroundStyle(.orange) }
      HStack {
        Button("Отмена") { dismiss() }.actionStyle().keyboardShortcut(.cancelAction)
        Spacer()
        Button("Скопировать") { export(copy: true) }.actionStyle()
        Button("Сохранить…") { export(copy: false) }.actionStyle(.accentColor).keyboardShortcut(.defaultAction)
      }
    }.padding(24).workspaceDialog(minimumWidth: 620).controlSize(.large)
      .onChange(of: options) { _, value in value.rememberExport(); issue = nil }
  }

  private func export(copy: Bool) {
    do {
      let text = try options.render(doc, labels: labels)
      if copy {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      } else {
        let panel = NSSavePanel()
        let ext = options.format.ext
        panel.nameFieldStringValue = path.deletingPathExtension().lastPathComponent + " — Экспорт." + ext
        if let folder = ProjectFolder.find(media.url) {
          panel.directoryURL = try folder.directory("Exports")
          panel.nameFieldStringValue = folder.info.title.replacingOccurrences(of: "/", with: "-") + "." + ext
        }
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !versions.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else {
          throw Failure("Выберите другое имя, чтобы сохранить версию транскрипции.")
        }
        try Data(text.utf8).write(to: url, options: .atomic)
      }
      dismiss()
    } catch { issue = error.localizedDescription }
  }
}

struct TranscriptFields: View {
  @Binding var options: TranscriptExport
  var body: some View {
    if options.format != .plain {
      HStack(spacing: 18) {
        if options.format.subtitles {
          Label("Время обязательно", systemImage: "clock").foregroundStyle(.secondary)
        } else { Toggle("Время", isOn: $options.times) }
        Toggle("Имена участников", isOn: $options.people)
        Toggle("Названия дорожек", isOn: $options.tracks)
      }
    }
  }
}
