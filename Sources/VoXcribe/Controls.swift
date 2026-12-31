import AppKit
import SwiftUI

private struct WorkspaceSizeKey: EnvironmentKey {
  static let defaultValue = CGSize(width: 1160, height: 780)
}

extension EnvironmentValues {
  var workspaceSize: CGSize {
    get { self[WorkspaceSizeKey.self] }
    set { self[WorkspaceSizeKey.self] = newValue }
  }
}

private struct WorkspaceDialog: ViewModifier {
  @Environment(\.workspaceSize) private var workspace
  let minimumWidth: CGFloat
  let preferredHeight: CGFloat?
  let fitContent: Bool

  func body(content: Content) -> some View {
    let size = WorkspaceLayout.dialogSize(in: workspace, minimumWidth: minimumWidth, preferredHeight: preferredHeight)
    content.frame(width: size.width, height: fitContent ? nil : size.height)
      .frame(maxHeight: size.height)
  }
}

extension View {
  func workspaceDialog(minimumWidth: CGFloat, preferredHeight: CGFloat? = nil, fitContent: Bool = false) -> some View {
    modifier(WorkspaceDialog(minimumWidth: minimumWidth, preferredHeight: preferredHeight, fitContent: fitContent))
  }
}

struct AppFooter: View {
  static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "VoXcribe"
  static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  static var title: String { version.map { name + " " + $0 } ?? name }

  // Only use surplus height. The footer must never shrink controls or make a list scroll.
  var body: some View {
    Color.clear.overlay(alignment: .bottomLeading) {
      ViewThatFits {
        branding(icon: 80, title: .system(size: 24, weight: .bold), version: .system(size: 14), gap: 12)
        branding(icon: 56, title: .system(size: 18, weight: .bold), version: .callout, gap: 9)
        branding(icon: 36, title: .headline, version: .caption, gap: 8)
        Color.clear.frame(height: 0)
      }
    }.allowsHitTesting(false)
  }

  private func branding(icon: CGFloat, title: Font, version: Font, gap: CGFloat) -> some View {
    HStack(spacing: gap) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: icon, height: icon)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(Self.name).font(title)
        if let number = Self.version {
          Text("Версия " + number).font(version).foregroundStyle(.secondary)
        }
      }
    }.fixedSize().padding(.top, max(14, icon * 0.3)).accessibilityElement(children: .combine)
  }
}

// One outline per panel. The shape follows the content, including inside scroll views.
private struct PanelSurface: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  let translucent: Bool
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: translucent ? 19 : 15, style: .continuous)
    let fill = scheme == .dark
      ? Color(white: 0.18)
      : Color.white
    content
      .background(fill.opacity(translucent ? 0.65 : 1), in: shape)
      .overlay(shape.strokeBorder(Color.primary.opacity(0.105), lineWidth: 1).allowsHitTesting(false))
  }
}

struct RecordingOptionsCard<Content: View>: View {
  let compact: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: compact ? 5 : 10) { content }
      .toggleStyle(.switch).font(.system(size: compact ? 13 : 14, weight: .medium))
      .padding(.horizontal, compact ? 12 : 17).padding(.vertical, compact ? 8 : 13)
      .controlSurface(translucent: true)
  }
}

private struct ActionStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.controlSize) private var size
  let tint: Color?
  let icon: Bool

  private var height: CGFloat {
    switch size {
    case .extraLarge: return 48
    case .large: return 34
    case .small, .mini: return 26
    default: return 30
    }
  }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: icon || tint != nil ? .medium : .regular))
      .lineLimit(1)
      .padding(.horizontal, icon ? 0 : 13)
      .frame(width: icon ? height : nil, height: height)
      .foregroundStyle(tint == nil ? Color.primary : Color.white)
      .background(tint ?? Color.primary.opacity(0.075), in: Capsule())
      .overlay(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0)))
      .contentShape(Capsule())
      .opacity(enabled ? 1 : 0.44)
  }
}

extension View {
  func actionStyle(_ tint: Color? = nil, icon: Bool = false) -> some View {
    buttonStyle(ActionStyle(tint: tint, icon: icon))
  }

  func controlSurface(translucent: Bool = false) -> some View {
    modifier(PanelSurface(translucent: translucent))
  }

  func workspacePopover<Panel: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .top,
                                     @ViewBuilder content: @escaping () -> Panel) -> some View {
    popover(isPresented: isPresented, arrowEdge: arrowEdge) {
      content().onExitCommand { isPresented.wrappedValue = false }
    }
  }

  func settingsPanel() -> some View {
    frame(maxWidth: .infinity, alignment: .leading).controlSurface()
  }
}

typealias ViewState<Value> = SwiftUI.State<Value>
