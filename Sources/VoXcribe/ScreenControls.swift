import AppKit
import SwiftUI
import ScreenCaptureKit

struct ScreenSourceRow: View {
  @ObservedObject var state: Session
  var compact = false
  @ViewState private var choosing = false

  private var title: String {
    if let plan = state.screenPlan { return plan.target.title }
    if state.automatic { return "Доступно при ручной записи" }
    return "Дисплей или окно"
  }

  var body: some View {
    let enabled = state.screenPlan != nil
    HStack(spacing: 8) {
      Button { choosing = true } label: {
        HStack(spacing: 8) {
          Image(systemName: state.screenPlan?.target.window == true ? "macwindow" : "display")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(enabled ? Color.green : Color.teal)
            .frame(width: 28, height: 28).background(Color.teal.opacity(0.12), in: Circle())
          if !compact {
            VStack(alignment: .leading, spacing: 3) {
              Text("Экран").font(.system(size: 14, weight: .semibold))
              HStack(spacing: 4) {
                Image(systemName: "chevron.down").font(.caption)
                Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
              }.foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help("Запись экрана · " + title).accessibilityLabel("Запись экрана · " + title)
        .workspacePopover(isPresented: $choosing, arrowEdge: .trailing) {
          ScreenChooser(state: state, presented: $choosing)
        }
      if !compact {
        Toggle("В запись · Экран", isOn: Binding(get: { enabled }, set: { on in
          if on { choosing = true } else { state.setScreen(nil) }
        })).labelsHidden().toggleStyle(RecorderSwitch(tint: .teal)).frame(width: 58)
        Button { choosing = true } label: {
          Image(systemName: "slider.horizontal.3").frame(width: 34, height: 30)
        }.buttonStyle(.plain).foregroundStyle(.secondary).frame(width: 54).help("Настроить запись экрана")
      }
    }.disabled(!state.allowsScreen)
  }
}

private struct ScreenChooser: View {
  @ObservedObject var state: Session
  @Binding var presented: Bool
  @ViewState private var targets: [ScreenTarget] = []
  @ViewState private var window = false
  @ViewState private var selection = ""
  @ViewState private var preview: CGImage?
  @ViewState private var previewID = ""
  @ViewState private var error: String?
  @ViewState private var blocked = false
  @ViewState private var refreshing = true
  @ViewState private var refresh = 0
  @ViewState private var restrict = false
  @ViewState private var mic = true
  @ViewState private var sound = true
  @AppStorage("screen.height") private var height = 1080
  @AppStorage("screen.fps") private var fps = 30
  @AppStorage("screen.hevc") private var hevc = false
  @AppStorage("screen.cursor") private var cursor = true
  @AppStorage("screen.clicks") private var clicks = false

  private var options: [ScreenTarget] { targets.filter { $0.window == window } }
  private var target: ScreenTarget? { options.first { $0.id == selection } }
  private var quality: ScreenQuality {
    state.screenFormat ?? ScreenQuality(height: height, fps: fps, hevc: hevc, cursor: cursor, clicks: clicks)
  }
  private var appAudio: Bool { restrict && target?.bundleID != nil }
  private var heightText: String {
    switch quality.height {
    case 0: return "Исходное"
    case 2160: return "4K"
    default: return "\(quality.height)p"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Label("Запись экрана", systemImage: "display").font(.title2.bold())
        Spacer()
        Button { presented = false } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
          .buttonStyle(.borderless).help("Закрыть")
      }
      Picker("Источник", selection: $window) {
        Label("Дисплей", systemImage: "display").tag(false)
        Label("Окно", systemImage: "macwindow").tag(true)
      }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
        .onChange(of: window) { _, _ in chooseFirst() }
      HStack {
        if !options.isEmpty {
          Picker("Источник видео", selection: Binding(get: { selection }, set: { select($0) })) {
            if target == nil { Text("Выберите источник").tag("") }
            ForEach(options) { item in Text(item.title).lineLimit(1).tag(item.id) }
          }.labelsHidden().lineLimit(1).truncationMode(.middle)
        } else {
          Text(refreshing ? "Ищем источники…" : "Нет доступных источников").foregroundStyle(.secondary)
          Spacer()
        }
        Button { refresh += 1 } label: { Image(systemName: "arrow.clockwise") }
          .help("Обновить список").disabled(refreshing)
      }
      ZStack {
        Color.black
        if let preview, previewID == selection, target != nil {
          Image(decorative: preview, scale: 1).resizable().scaledToFit()
        } else if let error {
          VStack(spacing: 10) {
            Text(error).multilineTextAlignment(.center).foregroundStyle(.white)
            if blocked {
              Button("Открыть настройки macOS") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                  NSWorkspace.shared.open(url)
                }
              }.actionStyle(.accentColor)
            }
          }.padding()
        } else if refreshing || target != nil { ProgressView().colorScheme(.dark) }
        else { Text("Выберите \(window ? "окно" : "дисплей")").foregroundStyle(.white) }
      }.frame(height: min(238, max(125, (NSScreen.main?.visibleFrame.height ?? 800) - 455)))
        .clipShape(RoundedRectangle(cornerRadius: 12))
      HStack {
        Toggle("Показывать курсор", isOn: $cursor)
        Spacer()
        Menu {
          Picker("Разрешение", selection: $height) {
            ForEach([720, 1080, 1440, 2160, 0], id: \.self) { h in
              Text(h == 0 ? "Исходное" : h == 2160 ? "4K" : "\(h)p").tag(h)
            }
          }
          Picker("Частота кадров", selection: $fps) {
            ForEach([15, 30, 60], id: \.self) { f in Text("\(f) к/с").tag(f) }
          }
          Picker("Кодек", selection: $hevc) { Text("H.264").tag(false); Text("H.265").tag(true) }
        } label: { Text("\(heightText) · \(quality.fps) к/с · \(quality.hevc ? "H.265" : "H.264")") }.fixedSize()
      }.disabled(state.screenFormat != nil)
      if #available(macOS 15, *) {
        Toggle("Подсвечивать клики", isOn: $clicks).disabled(state.screenFormat != nil)
      }
      VStack(spacing: 10) {
        HStack {
          Image(systemName: "speaker.wave.2.fill").foregroundStyle(.purple).frame(width: 24)
          VStack(alignment: .leading, spacing: 2) {
            Text("Звук").bold()
            if let app = target?.application, target?.bundleID != nil {
              Picker("Звук приложения", selection: $restrict) {
                Text("Только " + app).tag(true)
                Text("Все приложения").tag(false)
              }.labelsHidden().disabled(!sound)
            } else { Text("Все приложения").font(.callout).foregroundStyle(.secondary) }
          }
          Spacer()
          Toggle("Системный звук", isOn: $sound).labelsHidden().toggleStyle(RecorderSwitch(tint: .purple))
        }
        Divider()
        HStack {
          Image(systemName: "mic.fill").foregroundStyle(.blue).frame(width: 24)
          VStack(alignment: .leading, spacing: 2) {
            Text("Микрофон").bold()
            Text(state.routes.first?.title ?? "Не подключён").lineLimit(1).font(.callout).foregroundStyle(.secondary)
          }
          Spacer()
          Toggle("Микрофон", isOn: $mic).labelsHidden().toggleStyle(RecorderSwitch(tint: .blue))
        }
      }.padding(12).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
      Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        if state.screenPlan != nil {
          Button("Отключить видео") { state.setScreen(nil); presented = false }.actionStyle()
        }
        Spacer()
        if !state.capturing {
          Button("Применить") { apply(start: false) }.actionStyle().disabled(!ready)
        }
        Button { apply(start: true) } label: {
          Label(state.capturing ? "Применить" : "Начать запись", systemImage: state.capturing ? "checkmark" : "record.circle")
        }.actionStyle(.accentColor).controlSize(.large).disabled(!ready)
      }
    }.padding(18).frame(width: 480)
      .onAppear {
        mic = state.sources[0]
        sound = state.sources[1]
        window = state.screenPlan?.target.window ?? false
      }
      .task(id: refresh) { await load() }
      .task(id: "\(selection)-\(refresh)-\(cursor)-\(clicks)-\(refreshing)") { await renderPreview() }

      .onChange(of: state.capturing) { _, _ in presented = false }
  }

  private var ready: Bool { !refreshing && preview != nil && previewID == selection && target != nil && (mic || sound) && state.allowsScreen }
  private var hint: String {
    if !mic && !sound { return "Включите микрофон или звук системы." }
    if sound && appAudio { return "Слышны все окна приложения \(target?.application ?? "")." }
    if window { return sound ? "В кадре одно окно. Слышны все приложения." : "В кадре только выбранное окно." }
    return "В кадре весь дисплей, кроме окон VoXcribe."
  }

  private func apply(start: Bool) {
    guard let target, ready else { return }
    let plan = ScreenPlan(target: target, quality: quality, soundApp: appAudio ? target.bundleID : nil)
    state.configureScreen(plan, mic: mic, sound: sound, start: start)
    presented = false
  }

  private func select(_ id: String) {
    guard id != selection else { return }
    preview = nil
    restrict = id == state.screenPlan?.target.id ? state.screenAudioApp != nil : window
    selection = id
  }

  private func chooseFirst() { select(options.first?.id ?? "") }

  private func load() async {
    refreshing = true
    error = nil
    blocked = false
    preview = nil
    defer { refreshing = false }
    do {
      targets = try await ScreenTarget.available()
      let preferred = selection.isEmpty ? state.screenPlan?.target.id : selection
      if let preferred { select(options.contains(where: { $0.id == preferred }) ? preferred : "") }
      else { chooseFirst() }
    } catch {
      targets = []
      blocked = !CGPreflightScreenCaptureAccess()
      self.error = blocked
        ? "Разрешите VoXcribe запись экрана в настройках конфиденциальности macOS, затем обновите список."
        : error.localizedDescription
    }
  }

  private func renderPreview() async {
    guard !refreshing, let target else { return }
    preview = nil
    error = nil
    let previewQuality = ScreenQuality(height: 720, cursor: cursor, clicks: clicks)
    let size = state.displayCaptureSize ?? quality.dimensions(target.pixels)
    let config = target.configuration(size: previewQuality.dimensions(size), quality: previewQuality)
    do {
      while !Task.isCancelled {
        let image = try await SCScreenshotManager.captureImage(contentFilter: target.filter, configuration: config)
        try Task.checkCancellation()
        previewID = target.id
        preview = image
        try await Task.sleep(for: .milliseconds(650))
      }
    } catch {
      if !Task.isCancelled {
        preview = nil
        self.error = "Источник недоступен. Обновите список и выберите его заново."
      }
    }
  }
}
