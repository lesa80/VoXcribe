import SwiftUI

struct TranscriptChat: View {
  @AppStorage("projectStructureWidth") private var preferred = 0.0
  let doc: TranscriptDocument
  let media: Media
  @ObservedObject var job: Transcription
  @ObservedObject var focus: TranscriptFocus
  var previewPath: URL?
  var normalized = false
  var messagesOnly = false
  private var preview: Bool { previewPath != nil }
  private struct Destination: Equatable {
    let row: Int?
    let jump: Int
    let editing: Int?
  }

  var body: some View {
    if messagesOnly { messages } else { expanded }
  }

  private var expanded: some View {
    GeometryReader { area in
      let column = WorkspaceLayout.voiceWidth(area.size.width, preferred: preferred)
      HStack(alignment: .top, spacing: 0) {
        if let column {
          VStack(alignment: .leading, spacing: 10) {
            Text("Дорожки и участники").font(.title3.bold()).frame(height: 32)
            navigation
          }.frame(width: column)
          ColumnHandle(preferred: $preferred, width: column, bounds: WorkspaceLayout.structureBounds(area.size.width))
        }
        VStack(alignment: .leading, spacing: 4) {
          if preview || column == nil {
            HStack(spacing: 8) {
              if let previewPath {
                Text("Чат").font(.title3.bold())
                if normalized {
                  Text("Нормализованный").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                  job.open(media.url, existing: true, version: previewPath, keepPlayback: true)
                } label: {
                  Label("Развернуть", systemImage: "arrow.up.left.and.arrow.down.right")
                }.actionStyle().fixedSize().disabled(job.locked).help(previewPath.lastPathComponent)
              }
              if column == nil {
                VoicePopover(doc: doc, media: media, files: job.files, focus: focus, editing: !preview && job.reply != nil)
              }
            }.frame(height: 32)
          }
          messages
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private var navigation: some View {
    VoiceList(doc: doc, media: media, files: job.files, focus: focus, editing: !preview && job.reply != nil)
  }

  private var messages: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: preview ? 12 : 16) {
          ForEach(doc.rows) { row in
            bubble(row).id(row.id)
              .background(GeometryReader { geo in
                let frame = geo.frame(in: .named("chat"))
                Color.clear.preference(key: ChatBounds.self, value: [row.id: frame])
              })
          }
        }.padding(.horizontal, 4).padding(.vertical, 12)
          .background(ScrollListener(focus: focus))
      }.coordinateSpace(name: "chat")
        .overlay(GeometryReader { geo in
          Color.clear.preference(key: ChatBounds.self, value: [-1: geo.frame(in: .named("chat"))])
        }.allowsHitTesting(false))
        .onPreferenceChange(ChatBounds.self) { frames in
          guard let bounds = frames[-1] else { return }
          let fullyVisible = frames.compactMap { id, frame in
            id >= 0 && frame.minY >= -1 && frame.maxY <= bounds.height+1 ? id : nil
          }
          // Even one very long message can fill the entire chat viewport.
          focus.visible = Set(fullyVisible.isEmpty ? frames.compactMap { id, frame in
            id >= 0 && frame.maxY > 0 && frame.minY < bounds.height ? id : nil
          } : fullyVisible)
        }
        .onChange(of: Destination(row: focus.chatRow, jump: focus.jump,
                                  editing: preview ? nil : job.reply?.row.id), initial: true) { old, next in
          let manual = old.jump != next.jump
          if let editing = next.editing {
            if manual || old.editing != editing { proxy.scrollTo(editing, anchor: .center) }
            return
          }
          guard focus.selectedRow == nil, focus.following, let row = next.row, manual || !focus.visible.contains(row) else { return }
          // One scroll per destination, without an in-flight animation competing with the next click.
          proxy.scrollTo(row, anchor: .center)
        }
    }
  }

  private func seek(_ time: Double, row: TranscriptDocument.Row) {
    job.files.seek(media.url, to: min(time, media.duration))
    if job.reply == nil { focus.follow(turn: row.turn) }
  }

  private func bubble(_ row: TranscriptDocument.Row) -> some View {
    let mic = row.label == "Микрофон" || (media.isMeeting && row.label == "Вы")
    let system = row.label == "Система"
    let right = mic || (!media.isMeeting && !system && (row.track ?? 0) % 2 == 1)
    let color = voiceColor(track: row.track, name: row.label, media: media)
    let name = row.label.isEmpty ? "Запись" : row.label
    let active = focus.chatRow == row.id
    let hit = active ? focus.chatHit : nil
    let select = { focus.select(row: row.id) }
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return HStack(spacing: 0) {
      if right { Spacer(minLength: 30) }
      VStack(alignment: right ? .trailing : .leading, spacing: 6) {
        HStack(spacing: 8) {
          Label(name, systemImage: mic ? "mic.fill" : system ? "speaker.wave.2.fill" : "waveform")
            .foregroundStyle(color).lineLimit(1).fontWeight(.semibold)
            .onTapGesture(perform: select)
          if let time = row.time {
            Button { seek(row.cues.first?.start ?? time, row: row) } label: {
              Label(clockText(time), systemImage: hit != nil ? "speaker.wave.2.fill" : "play.fill")
                .labelStyle(.titleAndIcon).font(.caption.monospacedDigit())
                .foregroundStyle(active ? color : Color.secondary)
            }.buttonStyle(.plain).help("Перейти к реплике")
          }
          if row.removed {
            Text("Удалено").foregroundStyle(.red).font(.caption)
          } else if !preview && job.reply?.row.id == row.id {
            Text("Редактирование").foregroundStyle(color).font(.caption)
          } else if !preview {
            Button { job.editReply(row) } label: {
              ViewThatFits(in: .horizontal) {
                Label("Править", systemImage: "square.and.pencil")
                  .labelStyle(.titleAndIcon).font(.system(size: 12, weight: .medium))
                  .padding(.horizontal, 10).fixedSize()
                Image(systemName: "square.and.pencil")
                  .font(.system(size: 14, weight: .medium)).frame(width: 28)
              }
              .frame(height: 26)
              .foregroundStyle(Color.accentColor)
              .background(Color.accentColor.opacity(0.11), in: Capsule())
              .contentShape(Capsule())
            }.buttonStyle(.plain)
              .help("Править реплику").accessibilityLabel("Править реплику · " + name)
              .disabled(job.reply != nil)
          }
        }.font(.callout).padding(.horizontal, 4)
        if !preview, let draft = job.reply, draft.row.id == row.id {
          ReplyEditor(draft: draft, job: job, color: color)
        } else {
          ChatBody(row: row, doc: doc, color: color, hits: hit.map { [$0] } ?? [],
                   seek: { seek($0, row: row) }, manual: focus.suspend, selectRow: select)
            .frame(maxWidth: row.changes.isEmpty ? min(650, ceil((row.clean as NSString).size(
              withAttributes: [.font: NSFont.systemFont(ofSize: 15)]).width) + 3) : 650)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(shape.fill(color.opacity(active ? 0.17 : 0.095)).onTapGesture(perform: select))
            .overlay(shape.strokeBorder(color.opacity(active ? 0.45 : 0), lineWidth: 1).allowsHitTesting(false))
            .help("Щелчок — выделить участника, двойной щелчок — перейти к фразе")
            .contextMenu {
              if !preview {
                Button("Править реплику") { job.editReply(row) }
                  .disabled(row.removed || job.reply != nil)
              }
              Button("Скопировать реплику") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.clean, forType: .string)
              }.disabled(row.removed)
            }
        }
      }
      if !right { Spacer(minLength: 30) }
    }.frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
  }
}

private struct ChatBounds: PreferenceKey {
  static let defaultValue = [Int: CGRect]()
  static func reduce(value: inout [Int:CGRect], nextValue: () -> [Int:CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

private struct ScrollListener: NSViewRepresentable {
  let focus: TranscriptFocus
  final class Listener: NSView {
    weak var focus: TranscriptFocus?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      if let scroll = enclosingScrollView {
        NotificationCenter.default.addObserver(self, selector: #selector(manual),
          name: NSScrollView.willStartLiveScrollNotification, object: scroll)
      }
    }
    @objc func manual() { focus?.suspend() }
  }
  func makeNSView(context: Context) -> Listener { Listener() }
  func updateNSView(_ view: Listener, context: Context) { view.focus = focus }
}
