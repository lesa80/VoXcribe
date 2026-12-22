import SwiftUI

/// Stays above both transcript presentations, even when the document scrolls.
struct TranscriptActions: View {
  @ObservedObject var job: Transcription
  let media: Media
  let width: CGFloat
  private var editing: Bool { !job.chat && !job.review }
  private var needsSave: Bool { job.modified || job.resultURL == nil }

  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: width < 410 ? 5 : 7) {
        if job.reply != nil {
          Button { job.files.playhead.focus.jump += 1 } label: {
            Label("К реплике", systemImage: "scope")
          }.actionStyle().help("Вернуться к редактируемой реплике")
        } else {
          Button {
            if job.chat { job.editVisibleReply() }
            else if editing { job.chat = true }
            else { job.review = false }
          } label: {
            Label(editing ? "В чат" : "Править", systemImage: editing ? "bubble.left" : "pencil")
          }.actionStyle(needsSave ? nil : .accentColor).fixedSize()
            .help(job.chat ? "Править звучащую или первую видимую реплику" :
              (editing ? "Вернуться в чат с текущими правками" : "Изменить текст расшифровки"))
        }
        if job.resultURL != nil {
          Button { job.open(media.url) } label: {
            if width < 410 { Text("Распознать заново…") }
            else { Label("Распознать заново…", systemImage: "arrow.triangle.2.circlepath") }
          }.actionStyle().fixedSize().disabled(job.modified || job.reply != nil)
            .help(job.modified || job.reply != nil
              ? "Сначала сохраните копию или отмените правки"
              : "Выбрать модель и дорожки для новой расшифровки. Текущая версия сохранится.")
        }
        Spacer(minLength: 0)
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(job.text, forType: .string)
        } label: {
          if width >= 550 { Label("Копировать", systemImage: "doc.on.doc") }
          else { Image(systemName: "doc.on.doc") }
        }.actionStyle(icon: width < 550).help("Скопировать текст с применёнными правками без разметки")
          .accessibilityLabel("Скопировать текст")
        if let url = job.resultURL {
          Menu {
            Text(url.lastPathComponent)
            Divider()
            Button("Открыть TXT") { NSWorkspace.shared.open(url) }
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
          } label: {
            if width >= 450 {
              HStack(spacing: 6) {
                Image(systemName: "doc.text")
                Text(width >= 700 ? url.lastPathComponent : "Файл").truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption)
              }
            } else { Image(systemName: "ellipsis") }
          }.menuStyle(.button).menuIndicator(.hidden).actionStyle(icon: width < 450)
            .help("Действия с файлом " + url.lastPathComponent)
            .accessibilityLabel("Действия с файлом расшифровки")
        }
      }
      if job.hasChanges || job.review || needsSave {
        ChangesPanel(job: job, width: width)
      }
    }.padding(.vertical, 10)
  }
}

private struct ChangesPanel: View {
  @ObservedObject var job: Transcription
  let width: CGFloat
  private var needsSave: Bool { job.modified || job.resultURL == nil }

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 10) {
        Toggle("Показать правки", isOn: Binding(
          get: { job.review }, set: { if $0 != job.review { job.toggleReview() } }
        ))
          .toggleStyle(.switch).controlSize(.small).font(.headline)
          .disabled(!job.hasChanges || job.reply != nil)
          .help("Показать отличия от исходного распознавания")
          .accessibilityLabel("Показывать правки")
        if job.review {
          Text("Удалено").strikethrough().foregroundStyle(Color(nsColor: .diffRed))
          Text("Добавлено").underline().foregroundStyle(Color(nsColor: .diffGreen))
        }
        Spacer(minLength: 0)
        if needsSave && width >= 620 { actions }
        else if !needsSave && width >= 420 {
          Label("Сохранено", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
      }
      if needsSave && width < 620 {
        Divider()
        HStack(spacing: 10) {
          Spacer(minLength: 0)
          actions
        }
      }
    }.font(.callout).lineLimit(1)
      .padding(.horizontal, 12).padding(.vertical, 9)
      .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09))
        .allowsHitTesting(false))
  }

  private var actions: some View {
    Group {
      if job.modified && job.resultURL != nil {
        Button("Отменить все…", action: discardChanges).actionStyle()
          .help("Отменить все несохранённые правки")
          .accessibilityLabel("Отменить все несохранённые правки")
          .disabled(job.reply != nil)
      }
      Button(job.resultURL == nil ? "Сохранить…" : "Сохранить копию") {
        job.saveText(other: job.resultURL == nil)
      }.actionStyle(.accentColor).help("Сохранить текст и разметку в новых файлах")
    }.controlSize(.small)
  }

  private func discardChanges() {
    let alert = NSAlert()
    alert.messageText = "Отменить все несохранённые правки?"
    alert.informativeText = "Вернётся последняя сохранённая версия текста. Аудиозапись останется без изменений."
    alert.addButton(withTitle: "Продолжить правку").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Отменить правки").hasDestructiveAction = true
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    job.discardChanges()
  }
}
