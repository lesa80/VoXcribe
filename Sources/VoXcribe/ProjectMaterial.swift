import SwiftUI

struct ProjectMaterial: Identifiable {
  let id: ProjectSection
  let detail: String
  var description: String { id.rawValue + " · " + detail }
  var color: Color {
    switch id {
    case .audio, .transcript: .blue
    case .chat: .cyan
    case .video, .normalized: .purple
    case .documents: .orange
    }
  }
}

extension ProjectSummary {
  func materials(format: String, documents: [URL]) -> [ProjectMaterial] {
    var sources = Set<String>()
    for (index, clip) in videos.enumerated() {
      sources.insert(clip.source.rawValue + ":" + (clip.laneParticipant(index: index) ?? ""))
    }
    return [
      .init(id: .chat, detail: versions.isEmpty && normalized.isEmpty ? "Создать текст" : "Реплики и версии"),
      .init(id: .transcript, detail: versions.isEmpty ? "Распознать" : "Версий · \(versions.count)"),
      .init(id: .normalized, detail: !drafts.isEmpty ? "На проверке · \(drafts.count)" :
        normalized.isEmpty ? "Создать версию" : "Версий · \(normalized.count)"),
      .init(id: .audio, detail: "\(format) · дорожек \(tracks.count)"),
      .init(id: .video, detail: sources.isEmpty ? "Нет источников" : "Источников · \(sources.count)"),
      .init(id: .documents, detail: documents.isEmpty ? "Создать документ" : "Документов · \(documents.count)")
    ]
  }
}

struct ProjectMaterialRow: View {
  let item: ProjectMaterial
  let selected: Bool
  var body: some View {
    let child = item.id == .transcript || item.id == .normalized
    HStack(spacing: 9) {
      if !child {
        Image(systemName: item.id.symbol).font(.title3).foregroundStyle(item.color)
          .frame(width: 32, height: 32).background(item.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(item.id.rawValue).font(.system(size: child ? 13 : 14, weight: .semibold)).lineLimit(2)
        Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
      }
      Spacer(minLength: 0)
    }.padding(.horizontal, 10).padding(.vertical, child ? 8 : 11)
      .background(Color.accentColor.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 11))
      .contentShape(Rectangle())
  }
}

struct ColumnHandle: View {
  @Binding var preferred: Double
  let width: CGFloat
  let bounds: ClosedRange<CGFloat>
  var trailing = false
  var thickness: CGFloat = 24
  @ViewState private var start: CGFloat?
  @ViewState private var hovering = false

  var body: some View {
    let active = hovering || start != nil
    Rectangle().fill(active ? Color.accentColor.opacity(0.75) : Color(nsColor: .separatorColor))
      .frame(width: active ? 2 : 1)
      .overlay {
        Capsule().fill(active ? Color.accentColor : Color.secondary.opacity(0.5))
          .frame(width: 4, height: 32)
      }
      .frame(width: thickness).contentShape(Rectangle())
      .onHover { over in
        hovering = over
        if over { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
      }
      .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { drag in
        if start == nil { start = width }
        let target = (start ?? width) + drag.translation.width * (trailing ? -1 : 1)
        preferred = min(bounds.upperBound, max(bounds.lowerBound, target.rounded()))
      }.onEnded { _ in start = nil })
      .onTapGesture(count: 2) { preferred = 0 }
      .accessibilityElement()
      .accessibilityLabel("Ширина панели")
      .accessibilityValue("\(Int(width)) пунктов")
      .accessibilityAdjustableAction { direction in
        preferred = min(bounds.upperBound, max(bounds.lowerBound, width + (direction == .increment ? 10 : -10)))
      }
      .accessibilityAction(named: "Исходная ширина") { preferred = 0 }
      .help("Потяните, чтобы изменить ширину. Двойной щелчок вернёт исходную ширину.")
  }
}

/// One structural column for every material. A compact window exposes the same list in a popover.
struct MaterialSplit<List: View, Content: View>: View {
  let title: String
  @ViewBuilder let list: (@escaping () -> Void) -> List
  @ViewBuilder let content: () -> Content
  @AppStorage("projectStructureWidth") private var preferred = 0.0
  @ViewState private var show = false
  @Environment(\.projectFocus) private var focus
  var body: some View {
    GeometryReader { area in
      let width = focus ? nil : WorkspaceLayout.voiceWidth(area.size.width, preferred: preferred)
      HStack(alignment: .top, spacing: 0) {
        if let width {
          VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).frame(height: 34)
            list({})
          }.frame(width: width)
          ColumnHandle(preferred: $preferred, width: width, bounds: WorkspaceLayout.structureBounds(area.size.width))
        }
        VStack(alignment: .leading, spacing: 10) {
          if width == nil {
            Button { show.toggle() } label: {
              Label(title, systemImage: "sidebar.left")
            }.actionStyle().workspacePopover(isPresented: $show) {
              list({ show = false }).frame(width: 295, height: 375, alignment: .topLeading).padding()
            }
          }
          content()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
  }
}

private struct ProjectFocusKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var projectFocus: Bool {
    get { self[ProjectFocusKey.self] }
    set { self[ProjectFocusKey.self] = newValue }
  }
}

struct MaterialCard: View {
  let title: String
  let detail: String
  let symbol: String
  let color: Color
  var selected = false
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).font(.title3).foregroundStyle(color)
        .frame(width: 32, height: 32).background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.headline).lineLimit(3)
        Text(detail).foregroundStyle(.secondary).font(.callout).lineLimit(4)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(11).background(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04),
      in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle()).help(title + " · " + detail)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
