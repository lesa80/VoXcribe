import SwiftUI

struct TranscriptChat: View {
  let doc: TranscriptDocument
  let media: Media
  @ObservedObject var job: Transcription
  @ObservedObject var focus: TranscriptFocus
  private var target: Int? { focus.hits.first?.row }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 16) {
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
        .onAppear { scroll(proxy, force: true) }
        .onChange(of: target) { _, _ in scroll(proxy) }
        .onChange(of: job.reply?.row.id) { _, id in
          if let id { proxy.scrollTo(id, anchor: .center) }
        }
        .onChange(of: focus.jump) { _, _ in
          if let id = job.reply?.row.id { proxy.scrollTo(id, anchor: .center) }
          else { scroll(proxy, force: true) }
        }
    }
  }

  private func scroll(_ proxy: ScrollViewProxy, force: Bool = false) {
    guard job.reply == nil, focus.following, let target, force || !focus.visible.contains(target) else { return }
    withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.22)) {
      proxy.scrollTo(target, anchor: UnitPoint(x: 0.5,y: 0.4))
    }
  }
  private func seek(_ time: Double) {
    job.files.play(media.url, from: min(time, media.duration))
    if job.reply == nil { focus.follow() }
  }

  private func bubble(_ row: TranscriptDocument.Row) -> some View {
    let mic = row.label == "Микрофон" || (media.isMeeting && row.label == "Вы")
    let system = row.label == "Система"
    let right = mic || (!media.isMeeting && !system && (row.track ?? 0) % 2 == 1)
    let color: Color = mic ? .blue : media.isMeeting
      ? [Color.teal, .orange, .purple, .indigo, .pink][max(0, row.track ?? 0) % 5]
      : system ? .purple : .teal
    let name = row.label.isEmpty ? "Запись" : row.label
    let hits = focus.hits.filter { $0.row == row.id }
    let active = !hits.isEmpty
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return HStack(spacing: 0) {
      if right { Spacer(minLength: 30) }
      VStack(alignment: right ? .trailing : .leading, spacing: 6) {
        HStack(spacing: 8) {
          Label(name, systemImage: mic ? "mic.fill" : system ? "speaker.wave.2.fill" : "waveform")
            .foregroundStyle(color).lineLimit(1).fontWeight(.semibold)
          if let time = row.time {
            Button { seek(time) } label: {
              Label(clockText(time), systemImage: active ? "speaker.wave.2.fill" : "play.fill")
                .labelStyle(.titleAndIcon).font(.caption.monospacedDigit())
                .foregroundStyle(active ? color : Color.secondary)
            }.buttonStyle(.plain).help("Слушать с этой реплики")
          }
          if row.removed {
            Text("Удалено").foregroundStyle(.red).font(.caption)
          } else if job.reply?.row.id == row.id {
            Text("Редактирование").foregroundStyle(color).font(.caption)
          } else {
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
        if let draft = job.reply, draft.row.id == row.id {
          ReplyEditor(draft: draft, job: job, color: color)
        } else {
          ChatBody(row: row, doc: doc, color: color, hits: hits, seek: seek, manual: focus.suspend)
            .frame(maxWidth: row.changes.isEmpty ? min(650, ceil((row.clean as NSString).size(
              withAttributes: [.font: NSFont.systemFont(ofSize: 15)]).width) + 3) : 650)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(color.opacity(active ? 0.17 : 0.095), in: shape)
            .overlay(shape.strokeBorder(color.opacity(active ? 0.45 : 0), lineWidth: 1).allowsHitTesting(false))
            .help("Двойной щелчок — слушать с этой фразы")
            .contextMenu {
              Button("Править реплику") { job.editReply(row) }
                .disabled(row.removed || job.reply != nil)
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
