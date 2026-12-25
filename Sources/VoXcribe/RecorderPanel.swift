import AppKit
import Combine
import SwiftUI

private struct InRecorderWidget: EnvironmentKey {
  static let defaultValue = false
}

private extension EnvironmentValues {
  var inRecorderWidget: Bool {
    get { self[InRecorderWidget.self] }
    set { self[InRecorderWidget.self] = newValue }
  }
}

// NSSwitch desaturates in a non-key panel. Keep the source tint without
// activating the widget or taking keyboard focus away from the current app.
struct RecorderSwitch: ToggleStyle {
  let tint: Color
  var showLabel = false
  @Environment(\.inRecorderWidget) private var inWidget
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    if inWidget {
      Button { configuration.isOn.toggle() } label: {
        HStack(spacing: 8) {
          if showLabel { configuration.label }
          Capsule()
            .fill(configuration.isOn ? tint : Color.primary.opacity(0.15))
            .frame(width: 54, height: 24)
            .overlay(alignment: configuration.isOn ? .trailing : .leading) {
              Capsule().fill(.white).frame(width: 32, height: 20)
                .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1).padding(2)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isOn)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.switch) }
    } else {
      Toggle(configuration).toggleStyle(.switch).tint(tint)
    }
  }
}

private struct WidgetTransparency: View {
  @AppStorage("recorderWidgetTransparency") private var transparency = 20

  var body: some View {
    Picker("Прозрачность фона", selection: $transparency) {
      ForEach([0, 10, 20, 30, 40, 50, 60], id: \.self) { percent in
        Text("\(percent) %").tag(percent)
      }
    }.pickerStyle(.inline)
  }
}

struct RecorderWidgetButton: View {
  @ObservedObject var state: Session

  var body: some View {
    let enabled = state.recorderWidgetEnabled
    let hint = enabled ? "Скрыть виджет записи" : "Показать виджет записи поверх окон"
    Button { state.recorderWidgetEnabled.toggle() } label: {
      Image(systemName: enabled ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle")
        .font(.system(size: 14, weight: .medium))
    }.actionStyle(enabled ? .accentColor : nil, icon: true)
      .accessibilityLabel(hint)
      .accessibilityValue(enabled ? "Включено" : "Выключено")
      .help(hint)
      .contextMenu {
        Menu("Прозрачность виджета") { WidgetTransparency() }
      }
  }
}

struct RecorderSizeButton: View {
  @Binding var compact: Bool

  var body: some View {
    let action = compact ? "Развернуть панель записи" : "Свернуть до плашки"
    Button { compact.toggle() } label: {
      Image(systemName: compact ? "chevron.down" : "chevron.up")
    }.actionStyle(icon: true).accessibilityLabel(action).help(action)
  }
}

// NSPanel normally hides on deactivation. This one lives independently of the workspace.
@MainActor final class RecorderWidgetPanel: NSPanel {
  override var canBecomeMain: Bool { false }
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { close() }
}

struct WidgetDragArea: NSViewRepresentable {
  final class Handle: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }
  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) {}
}

struct RecorderWidget: View {
  @ObservedObject var state: Session
  @AppStorage("recorderWidgetTransparency") private var transparency = 20
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
    let opacity = reduceTransparency ? 1.0 : 1 - Double(min(60, max(0, transparency))) / 100
    VStack(spacing: 0) {
      if !state.recorderWidgetCompact {
        HStack(spacing: 10) {
          HStack(spacing: 9) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            Text("Запись · VoXcribe").font(.headline)
            Spacer()
          }.frame(height: 34).overlay(WidgetDragArea()).help("Перетащите виджет за заголовок")
          RecorderSizeButton(compact: $state.recorderWidgetCompact)
          Menu {
            WidgetTransparency()
          } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 30, height: 30)
          }.menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 30, height: 30).background(.primary.opacity(0.075), in: Circle())
            .help("Прозрачность фона").accessibilityLabel("Прозрачность фона")
        }.padding(.leading, 18).padding(.trailing, 14).padding(.top, 8)
      }
      RecorderControls(state: state, wave: 28, surface: .widget)
        .environment(\.inRecorderWidget, true)
    }
    .background(Color(nsColor: .windowBackgroundColor).opacity(opacity), in: shape)
    .clipShape(shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.16)).allowsHitTesting(false))
  }
}

@MainActor final class RecorderWindow: NSObject, NSWindowDelegate {
  private let state: Session
  private var subscriptions = Set<AnyCancellable>()
  private(set) var window: NSWindow?

  init(state: Session) {
    self.state = state
    super.init()
    state.$recorderWidgetEnabled.removeDuplicates().receive(on: DispatchQueue.main)
      .sink { [weak self] enabled in self?.setEnabled(enabled) }.store(in: &subscriptions)
    state.$recorderWidgetCompact.removeDuplicates().receive(on: DispatchQueue.main)
      .sink { [weak self] compact in self?.resize(compact: compact) }.store(in: &subscriptions)
  }

  private func setEnabled(_ enabled: Bool) {
    guard enabled else {
      window?.orderOut(nil)
      window?.delegate = nil
      window?.contentView = nil
      window = nil
      return
    }
    if window == nil {
      let panel = RecorderWidgetPanel(contentRect: NSRect(x: 0, y: 0, width: 398, height: 520),
        styleMask: [.nonactivatingPanel, .resizable], backing: .buffered, defer: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hidesOnDeactivate = false
      panel.canHide = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.isExcludedFromWindowsMenu = true
      panel.hasShadow = true
      panel.title = "Запись · VoXcribe"
      panel.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: RecorderWidget(state: state))
      host.sizingOptions = []
      panel.contentView = host
      panel.contentMinSize = NSSize(width: 360, height: RecorderControls.stripHeight)
      panel.contentMaxSize = NSSize(width: 620, height: 1000)
      panel.center()
      panel.setFrameAutosaveName("VoXcribeRecorder")
      panel.delegate = self
      window = panel
      resize(compact: state.recorderWidgetCompact)
      panel.level = .floating
      panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }
    if window?.isVisible == false { window?.orderFrontRegardless() }
  }

  // AppKit autosaves the current frame. Keep the strip's own origin even while
  // the larger panel is moved or shifted up to fit above the Dock.
  private let stripOriginKey = "recorderWidgetStripOrigin"
  private var adjustingFrame = false

  func windowDidMove(_ notification: Notification) {
    guard !adjustingFrame, let window, window.frame.height == RecorderControls.stripHeight else { return }
    UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: stripOriginKey)
  }

  private func resize(compact: Bool) {
    guard let window else { return }
    adjustingFrame = true
    defer { adjustingFrame = false }
    let frame = window.frame
    let saved = UserDefaults.standard
    let key = "recorderExpandedHeight"
    let strip = RecorderControls.stripHeight
    if compact && frame.height >= 260 { saved.set(frame.height, forKey: key) }
    let expanded = frame.height >= 260 ? frame.height : (saved.double(forKey: key) > 0 ? saved.double(forKey: key) : 520)
    let height = compact ? strip : min(1000, window.screen?.visibleFrame.height ?? 1000, max(260, expanded))
    var next = NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    var target = window.screen
    if compact, let origin = saved.string(forKey: stripOriginKey) {
      let point = NSPointFromString(origin)
      if let display = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
        next.origin = point
        target = display
      }
    }
    if let visible = target?.visibleFrame {
      next.origin.x = max(visible.minX, min(visible.maxX - next.width, next.minX))
      next.origin.y = max(visible.minY, min(visible.maxY - height, next.minY))
    }
    // Relax the old constraint first.
    window.contentMinSize = NSSize(width: 360, height: strip)
    window.contentMaxSize = NSSize(width: 620, height: compact ? strip : 1000)
    if !compact { window.contentMinSize = NSSize(width: 360, height: 260) }
    window.setFrame(next, display: true)
    if compact { saved.set(NSStringFromPoint(window.frame.origin), forKey: stripOriginKey) }
  }

  func windowWillClose(_ notification: Notification) {
    state.recorderWidgetEnabled = false
  }
}
