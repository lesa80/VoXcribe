import SwiftUI

@MainActor final class ReplyDraft: ObservableObject {
  let row: TranscriptDocument.Row
  @Published var text: String
  init(_ row: TranscriptDocument.Row) {
    self.row = row
    text = row.clean
  }

  var changed: Bool { !row.clean.utf8.elementsEqual(text.utf8) }
  var warning: String? {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "Введите текст реплики."
    }
    if changed && TranscriptDocument.containsTimestamp(text) {
      return "Для изменения таймкодов откройте вкладку «Текст»."
    }
    return nil
  }
}

struct ReplyEditor: View {
  @ObservedObject var draft: ReplyDraft
  let job: Transcription
  let color: Color
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("Текст реплики", text: $draft.text, axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: 15)).lineLimit(2...6)
        .focused($focused).accessibilityLabel("Текст реплики")
        .onSubmit { if draft.warning == nil { job.applyReply() } }
        .onExitCommand { job.cancelReply() }
      if let warning = draft.warning {
        Text(warning).foregroundStyle(.red).font(.callout)
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Отмена") { job.cancelReply() }.actionStyle().help("Отменить правку реплики (Esc)")
        Button("Применить") { job.applyReply() }
          .actionStyle(.accentColor).disabled(draft.warning != nil || !draft.changed)
          .help("Применить правку в расшифровке (Return)")
      }.controlSize(.small)
    }
    .padding(12).frame(maxWidth: 678)
    .background(color.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(color.opacity(0.6), lineWidth: 1.5)
      .allowsHitTesting(false))
    .onAppear { focused = true }
  }
}
