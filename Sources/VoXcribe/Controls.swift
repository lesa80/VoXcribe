import SwiftUI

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

  func settingsPanel() -> some View {
    frame(maxWidth: .infinity, alignment: .leading).controlSurface()
  }
}
