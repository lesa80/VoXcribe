import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct TimerDisplay: View {
  @ObservedObject var state: Session
  var small = false
  var body: some View {
    VStack(spacing: small ? 7 : 12) {
      Text(clockText(state.elapsed))
        .font(.system(size: small ? 34 : 55, weight: .medium, design: .rounded)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.75)
        .accessibilityLabel("Длительность " + clockText(state.elapsed))
        .frame(maxWidth: .infinity)
      RecordingActions(state: state, compact: small)
    }.frame(maxWidth: .infinity)
  }
}

struct SignalView: View {
  let bars: [CGFloat]
  let tint: Color
  let name: String
  let height: CGFloat
  var waitingForSystemAudio = false
  var body: some View {
    if waitingForSystemAudio {
      let roomy = height >= 62
      HStack(spacing: roomy ? 11 : 6) {
        Image(systemName: "speaker.slash.fill")
          .font(.system(size: roomy ? 16 : 12, weight: .medium))
          .foregroundStyle(.orange)
          .frame(width: roomy ? 34 : 18, height: roomy ? 34 : 16)
          .background(.orange.opacity(roomy ? 0.15 : 0), in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          Text(roomy ? "Ждём системный звук" : "Ждём звук · запись идёт")
            .font(.system(size: roomy ? 14 : 12, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.8)
          if roomy {
            Text("Запись идёт. Звук добавится автоматически.")
              .font(.system(size: 12)).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        if roomy { Spacer(minLength: 0) }
      }
      .padding(.horizontal, roomy ? 12 : 5)
      .frame(maxWidth: .infinity, minHeight: min(height, roomy ? 72 : 30))
      .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.orange.opacity(0.22)))
      .frame(height: height)
      .accessibilityElement(children: .combine)
      .help("Запись продолжается. Когда появится системный звук, он попадёт в тот же файл.")
    } else {
      waveform
    }
  }

  private var waveform: some View {
    Canvas { context, size in
      let pitch = size.width / CGFloat(bars.count)
      let width = min(2.26, pitch * 0.74)
      for (i, level) in bars.enumerated() {
        let x = (CGFloat(i) + 0.5) * pitch
        let height = width + level * (size.height - width)
        let rect = CGRect(
          x: x - width / 2, y: (size.height - height) / 2, width: width, height: height)
        let alpha = level > 0 ? 0.85 : 0.30
        context.fill(
          Path(roundedRect: rect, cornerRadius: width / 2), with: .color(tint.opacity(alpha)))
      }
    }.frame(height: height).accessibilityLabel("Волна · " + name)
  }
}

private struct SourceRow: View {
  @ObservedObject var state: Session
  let index: Int
  let height: CGFloat
  private var mic: Bool { index == 0 }
  private var name: String { mic ? "Микрофон" : "Системный звук" }
  private var tint: Color { mic ? .blue : .purple }
  private var enabled: Bool {
    if state.meetingContext {
      return mic ? state.conference.options.own : state.conference.options.backup
    }
    return state.sources[index]
  }
  private var route: AudioRoute { state.routes[index] }
  private func option(_ device: Device?) -> some View {
    let name = device?.name ?? route.systemName
    return Button {
      state.changeDevice(index, device)
    } label: {
      if route.preferredUID == (device?.uid ?? "") {
        Label(name, systemImage: "checkmark")
      } else {
        Text(name)
      }
    }
  }
  private var devices: some View {
    Menu {
      option(nil)
      if !route.devices.isEmpty {
        Divider()
        ForEach(route.devices) { device in option(device) }
      }
      Divider()
      Button("Обновить устройства") { state.refresh() }
    } label: {
      HStack(spacing: 4) {
        Text(route.title).lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
      }.foregroundStyle(.secondary).font(.system(size: 12))
    }.menuStyle(.borderlessButton).menuIndicator(.hidden)
      .fixedSize(horizontal: false, vertical: true).help(route.title)
  }

  var body: some View {
    let color: Color = enabled ? tint : .secondary
    VStack(spacing: 3) {
      HStack(spacing: 8) {
        Image(systemName: mic ? "mic.fill" : "speaker.wave.2.fill")
          .font(.system(size: 15, weight: .medium)).foregroundStyle(color)
          .frame(width: 28, height: 30).background(color.opacity(0.115), in: Circle())
        Text(mic ? "Микрофон" : state.meetingContext ? "Резерв" : "Система")
          .font(.system(size: 14, weight: .semibold)).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Toggle(
          name,
          isOn: Binding(
            get: { enabled },
            set: { value in
              if state.meetingContext {
                if mic {
                  state.conference.options.own = value
                } else {
                  state.conference.options.backup = value
                }
              } else {
                state.toggle(index)
              }
            })
        )
        .labelsHidden().toggleStyle(RecorderSwitch(tint: tint)).accessibilityLabel("В запись · " + name)
        .disabled(
          state.meetingRecording
            || (!state.meetingContext && route.devices.isEmpty && !enabled))
        .frame(width: 58)
        .help(state.meetingContext ? name + " встречи" : "Включить дорожку в запись")
        if !state.meetingContext {
          let hint = enabled ? "Речь с этого источника запускает запись и продлевает её" : "Сначала включите источник в запись"
          Toggle("Автозапись по речи · " + name, isOn: Binding(
            get: { state.speechTrigger(index) },
            set: { state.setSpeechTrigger(index, enabled: $0) }
          )).labelsHidden().toggleStyle(RecorderSwitch(tint: tint))
            .disabled(!enabled || !state.canToggleSpeech)
            .frame(width: 54).help(hint).accessibilityHint(hint)
        }
      }
      Group {
        if state.meetingContext && mic {
          Text("Микрофон встречи").font(.callout).foregroundStyle(.secondary)
        } else {
          devices.disabled(state.meetingRecording)
        }
      }.padding(.leading, 35).frame(maxWidth: .infinity, alignment: .leading)
      if !mic, enabled, let app = state.screenAudioApp {
        Text("Только " + (state.screenPlan?.target.application ?? app))
          .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 35)
      }
      SignalView(
        bars: state.meters.waveforms[index].bars, tint: color, name: name, height: height,
        waitingForSystemAudio: !mic && state.meters.waitingForSystemAudio
      ).opacity(enabled ? 1 : 0.52)
    }
  }
}

struct RecordingActions: View {
  @ObservedObject var state: Session
  let compact: Bool
  var strip: RecorderControls.Surface?

  private var symbol: String {
    if state.meetingContext { return state.conference.lost ? "wifi.exclamationmark" : "person.2.fill" }
    if state.screenPlan != nil { return "display" }
    if state.waiting { return "waveform" }
    if state.sources[0] { return "mic.fill" }
    return state.sources[1] ? "speaker.wave.2.fill" : "mic.slash.fill"
  }

  private var color: Color {
    switch state.phase {
    case .recording: return state.waiting || state.conference.lost ? .orange : .red
    case .paused: return .orange
    case .idle where state.meetingContext: return state.conference.connected ? .teal : .orange
    case .idle: return state.sources.contains(true) ? .teal : .secondary
    default: return .accentColor
    }
  }

  private var caption: String {
    if state.pendingAutoStop != nil { return "Запись остановлена" }
    if state.phase == .paused { return state.waiting ? "Ожидание на паузе" : "На паузе" }
    if state.meetingContext && state.conference.connected {
      return state.meetingRecording ? "Запись встречи" : "Во встрече"
    }
    if state.phase == .recording && state.automatic && !state.waiting && state.silence < 2 {
      return "Запись по речи"
    }
    return state.status
  }

  private var status: some View {
    HStack(spacing: 6) {
      Image(systemName: symbol).foregroundStyle(color)
        .font(.system(size: compact ? 15 : 17, weight: .semibold)).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        let showTitle = state.meetingContext && state.conference.connected && !state.conference.roomTitle.isEmpty
        Text(caption).font(.system(size: 13, weight: .medium)).lineLimit(showTitle ? 1 : 2)
          .minimumScaleFactor(0.84).fixedSize(horizontal: false, vertical: true)
        if showTitle {
          Text(state.conference.roomTitle).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
        }
        ElapsedTime(time: state.processing).font(.caption)
      }
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
    .help(state.meetingContext ? state.status + " · " + state.conference.recordingTitle : state.status)
  }

  private func action(_ command: Session.RecordingCommand, tint: Color? = nil,
                      iconOnly: Bool = false, textOnly: Bool = false) -> some View {
    let title = switch command {
    case .pause: state.waiting ? "Приостановить ожидание" : "Пауза"
    case .resume: "Продолжить"
    default: command.title
    }
    return Button { state.perform(command) } label: {
      HStack(spacing: 6) {
        if !textOnly { Image(systemName: command.symbol) }
        if !iconOnly { Text(title) }
      }.font(.system(size: compact ? 13 : 14, weight: .semibold))
    }
    .actionStyle(tint, icon: iconOnly).fixedSize()
    .disabled(!state.allows(command))
    .accessibilityLabel(title)
    .help(command == .recordNow ? "Записывать до нажатия «Стоп», затем снова ждать речь" : title)
  }

  @ViewBuilder private var stripActions: some View {
    if state.busy || state.pendingAutoStop != nil {
      ProgressView().controlSize(.small).frame(width: 30).help(caption)
    } else if state.waiting && state.phase == .recording {
      action(.recordNow, tint: .accentColor, iconOnly: true)
      action(.pause, iconOnly: true)
    } else if state.capturing && !state.waiting {
      action(state.recordingCommand, tint: state.phase == .paused ? .accentColor : nil, iconOnly: true)
      action(.stop, tint: .red, iconOnly: true)
    } else {
      action(state.recordingCommand, tint: .accentColor, iconOnly: true)
    }
  }

  private var stripView: some View {
    HStack(spacing: 5) {
      HStack(spacing: 6) {
        if strip == .widget {
          Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).font(.caption)
        }
        HStack(spacing: 4) {
          Circle().fill(color).frame(width: 7, height: 7)
          Text(clockText(state.elapsed))
            .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).fixedSize()
        }.accessibilityElement(children: .combine)
          .accessibilityLabel(caption + " · " + clockText(state.elapsed))
        CompactLevels(state: state, meeting: state.conference)
      }.frame(maxWidth: .infinity).frame(height: 46)
        .overlay { if strip == .widget { WidgetDragArea(state: state) } }
        .help(strip == .widget ? caption + " · Перетащите виджет за таймер" : caption)
      if !state.meetingContext { ScreenSourceRow(state: state, compact: true) }
      stripActions
      if strip == .widget && state.hasActiveRecording { LiveWidgetButton(state: state) }
      if strip != .widget || state.liveWidget == .closed {
        RecorderSizeButton(compact: strip == .widget ? $state.recorderWidgetCompact : $state.recorderSidebarCompact)
          .overlay(alignment: .topTrailing) {
            if state.meetingOffer != nil || (state.recovery != nil && state.phase == .idle) {
              Circle().fill(.orange).frame(width: 8, height: 8).allowsHitTesting(false)
            }
          }
      }
      RecorderWidgetButton(state: state)
    }.controlSize(.regular).padding(.horizontal, 10).frame(height: RecorderControls.stripHeight)
  }

  var body: some View {
    if strip != nil { stripView } else { fullView }
  }

  private var fullView: some View {
    GeometryReader { bounds in
      if compact && !state.busy && state.phase == .idle {
        Button { state.perform(state.recordingCommand) } label: {
          Label(state.recordingCommand.title, systemImage: state.recordingCommand.symbol)
            .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity)
        }.actionStyle(.accentColor).controlSize(.large)
          .disabled(!state.allows(state.recordingCommand)).help(caption)
          .frame(maxHeight: .infinity)
      } else {
        HStack(spacing: 5) {
          if compact && state.capturing && !state.waiting {
            Text(clockText(state.elapsed)).monospacedDigit().font(.headline)
              .foregroundStyle(color).frame(maxWidth: .infinity).help(caption)
          } else if !compact || state.busy || state.phase == .paused {
            status
          } else { Spacer(minLength: 0) }
          if state.waiting && state.phase == .recording {
            action(.recordNow, tint: .accentColor, textOnly: bounds.size.width < 350)
            action(.pause, iconOnly: true)
          } else if state.capturing && !state.waiting {
            action(state.recordingCommand, tint: state.phase == .paused ? .accentColor : nil,
                   iconOnly: bounds.size.width < 375)
            action(.stop, tint: .red)
          } else if !state.busy {
            action(state.recordingCommand, tint: .accentColor)
          }
          if compact && !state.hasActiveRecording && !state.busy && state.phase != .paused { Spacer(minLength: 0) }
        }
        .controlSize(compact ? .regular : .extraLarge)
        .padding(.leading, 14).padding(.trailing, 5)
        .frame(width: bounds.size.width, height: bounds.size.height)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false))
      }
    }.frame(height: compact ? 44 : 58)
  }
}

private struct MeetingOffer: View {
  @ObservedObject var state: Session
  let room: String
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Вы вошли во встречу · " + state.conference.recordingTitle,
        systemImage: "person.2.fill")
        .font(.headline).lineLimit(1).help(state.conference.recordingTitle)
      Text(state.phase == .paused ? "Обычная запись на паузе." : "Обычная запись продолжается.")
        .font(.callout).foregroundStyle(.secondary)
      Button {
        state.resolveMeetingOffer(room: room, switchToMeeting: true)
      } label: {
        Text("Сохранить и перейти к встрече").frame(maxWidth: .infinity)
      }.actionStyle(.accentColor)
      Button {
        state.resolveMeetingOffer(room: room, switchToMeeting: false)
      } label: {
        Text(state.phase == .paused ? "Оставить на паузе" : "Продолжить обычную")
          .frame(maxWidth: .infinity)
      }.actionStyle()
    }.padding(12).controlSurface(translucent: true)
  }
}

private struct SourcePanel: View {
  @ObservedObject var state: Session
  @ObservedObject var filter: AppFilter
  @ObservedObject var meeting: Conference
  let compact: Bool
  let wave: CGFloat
  @AppStorage("stopAfter") private var seconds = 30
  @AppStorage("settingsPage") private var settingsPage = 0

  private var speechDetail: String {
    if meeting.room != nil {
      return state.speechEnabled ? "Возобновится после встречи" : "Доступно после выхода из комнаты"
    }
    if state.speechSuspended { return "Включится после ручной записи" }
    if state.manualContinuation { return "Запись продолжится до нажатия «Стоп»" }
    if state.pendingSaves > 0 { return "Проверка речи и сохранение" }
    if state.automatic && state.waiting && state.rejected > 0 {
      return "Отброшено без речи: " + String(state.rejected)
    }
    if !state.sources.contains(true) { return "Источники выключены" }
    if !state.transcription.autoReady { return "Нужны GigaAM-v4 и Silero VAD" }
    if state.sources[1] && filter.restricted {
      if filter.selected.isEmpty { return "Добавьте приложения в настройках" }
      return filter.selected.values.sorted().joined(separator: ", ") + " · " + String(seconds)
        + " с без речи"
    }
    if !state.speechEnabled { return "Автозапись по речи" }
    return state.phase == .paused ? "Ожидание на паузе" : state.autoLabel
  }

  var body: some View {
    let monitors = MeetingMonitor.configured(meeting).filter { $0.enabled.wrappedValue }
    RecordingOptionsCard(compact: compact) {
      HStack(spacing: 8) {
        HStack(spacing: 5) {
          Text("Источники").font(.headline)
          Button { settingsPage = 1; state.showingSettings = true } label: {
            Image(systemName: "gearshape").frame(width: 24, height: 24)
          }.buttonStyle(.plain).foregroundStyle(.secondary)
            .help("Настройки автозаписи").accessibilityLabel("Настройки автозаписи")
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !state.meetingContext {
          Text("В запись").frame(width: 58).help("Какие дорожки попадут в файл")
          Text("Авто").frame(width: 54).help("Автоматический запуск записи")
        } else {
          Text("Звук встречи").lineLimit(1)
        }
      }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
      Divider()
      SourceRow(state: state, index: 0, height: wave)
      Divider()
      SourceRow(state: state, index: 1, height: wave)
      if !state.meetingContext { Divider(); ScreenSourceRow(state: state) }
      if !state.meetingContext || state.speechEnabled {
        HStack(spacing: 5) {
          ElapsedTime(time: state.autoProcessing)
          Text(speechDetail).lineLimit(2).help(speechDetail)
          Spacer(minLength: 0)
          if state.automatic, state.sources[0], let db = state.noiseDB {
            Text("Фон \(db) дБFS").fixedSize().help("Уровень фонового шума микрофона")
          } else if state.transcription.autoReady && !filter.restricted && !state.meetingContext {
            Text("Пауза · \(seconds) с").fixedSize().help("Пауза без речи до завершения записи")
          }
        }.font(.caption).foregroundStyle(.secondary)
      }
      ForEach(monitors) { monitor in
        Divider()
        HStack(spacing: 8) {
          Image(systemName: "person.2.fill").foregroundStyle(Color.teal)
            .frame(width: 28, height: 30).background(Color.teal.opacity(0.115), in: Circle())
          VStack(alignment: .leading, spacing: 2) {
            Text(monitor.title).font(.system(size: 14, weight: .semibold))
            Text("Автозапись при входе")
              .font(.caption).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
          Toggle("Автозапись при входе в " + monitor.title, isOn: monitor.automatic)
            .labelsHidden().toggleStyle(RecorderSwitch(tint: .blue)).disabled(!monitor.canSetAuto).frame(width: 54)
            .help("Записывать при входе в " + monitor.title)
        }
      }
    }
  }
}

private struct CompactLevels: View {
  @ObservedObject var state: Session
  @ObservedObject var meeting: Conference

  private func row(_ name: String, symbol: String, tint: Color, enabled: Bool, bars: [CGFloat]) -> some View {
    HStack(spacing: 3) {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 14)
      SignalView(bars: enabled && state.phase == .recording ? Array(bars.suffix(20)) : Array(repeating: 0, count: 20),
                 tint: enabled ? tint : .secondary, name: name, height: 12)
    }.foregroundStyle(enabled ? tint : Color.secondary)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(name + (enabled ? "" : " выключен"))
  }

  var body: some View {
    let mic = state.meetingContext ? meeting.options.own : state.sources[0]
    let system = state.meetingContext ? meeting.options.backup : state.sources[1]
    VStack(spacing: 2) {
      row("Микрофон", symbol: mic ? "mic.fill" : "mic.slash.fill", tint: .blue,
          enabled: mic, bars: state.meters.waveforms[0].bars)
      if state.meetingContext {
        let tracks = meeting.meters.filter { $0.key != "self" }.values
        let bars = (Waveform.width - 20..<Waveform.width).map { i in
          tracks.reduce(CGFloat.zero) { max($0, $1.wave.bars[i]) }
        }
        row("Участники встречи", symbol: "person.2.fill", tint: .teal, enabled: true, bars: bars)
      }
      let waiting = state.meters.waitingForSystemAudio && system
      row("Система", symbol: !system || waiting ? "speaker.slash.fill" : "speaker.wave.2.fill",
          tint: waiting ? .orange : .purple, enabled: system, bars: state.meters.waveforms[1].bars)
    }.frame(minWidth: 32, maxWidth: .infinity)
  }
}

struct RecorderControls: View {
  enum Surface { case sidebar, widget }
  @ObservedObject var state: Session
  let wave: CGFloat

  var surface: Surface = .sidebar
  static let stripHeight: CGFloat = 56
  var body: some View {
    let compact = surface == .widget ? state.recorderWidgetCompact : state.recorderSidebarCompact
    if state.screenCountdown > 0 {
      HStack {
        Label("Запись через \(state.screenCountdown)…", systemImage: "display").font(.headline)
        Spacer()
        Button("Отменить") { state.cancelCountdown() }.actionStyle()
      }.padding(.horizontal, 14).frame(height: Self.stripHeight)
    } else if compact {
      if surface == .widget {
        RecordingActions(state: state, compact: true, strip: surface)
      } else {
        RecordingActions(state: state, compact: true, strip: surface)
          .controlSurface(translucent: true).padding(.horizontal, 7).padding(.vertical, 8)
      }
    } else {
      expanded
    }
  }

  private var expanded: some View {
    let blocked = state.asking || state.busy || state.pendingAutoStop != nil
    return VStack(spacing: 0) {
      HStack(spacing: 6) {
        RecordingActions(state: state, compact: true).disabled(blocked)
        if surface == .widget && state.hasActiveRecording { LiveWidgetButton(state: state) }
        if surface == .sidebar { RecorderSizeButton(compact: $state.recorderSidebarCompact) }
        RecorderWidgetButton(state: state)
      }.padding(.horizontal, 14).padding(.top, 8)
      ScrollView {
        VStack(spacing: 12) {
          if let room = state.meetingOffer { MeetingOffer(state: state, room: room) }
          if state.recovery != nil && state.phase == .idle {
            Button("Восстановить незавершённую запись") { state.recover() }.actionStyle()
          }
          SourcePanel(state: state, filter: state.appFilter, meeting: state.conference, compact: true, wave: wave)
          if state.conference.anyAvailable {
            MeetingControls(meeting: state.conference, state: state, compact: true)
          }
        }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 12)
          .disabled(blocked)
      }.scrollBounceBehavior(.basedOnSize)
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

struct Widget: View {
  @AppStorage("workspaceSidebarWidth") private var sidebarWidth = 0.0
  static let breakpoint = WorkspaceLayout.pairWidth
  @ObservedObject var files: Recordings
  @ObservedObject var state: Session
  @ObservedObject var job: Transcription
  init(state: Session) {
    self.state = state
    self.files = state.recordings
    self.job = state.transcription
  }
  @ViewBuilder private var content: some View {
    if let setup = job.setup {
      WelcomeView(job: job, setup: setup)
    } else {
      workspace
    }
  }
  private var workspace: some View {
    GeometryReader { g in
      let layout = WorkspaceLayout(size: g.size, compact: state.hideLibrary, preferred: sidebarWidth)
      let editor = job.inEditor
      if state.showingSettings {
        SettingsView(
          meeting: state.conference, folder: state.recordingFolder, filter: state.appFilter,
          transcription: job, session: state,
          recordingStatus: (state.capturing || state.busy)
            ? state.status + " · " + clockText(state.elapsed) : nil
        ) { state.closeSettings() }
      } else if layout.compact {
        if state.recorderSidebarCompact {
          VStack(spacing: 0) {
            RecorderControls(state: state, wave: 16)
            Library(m: files, job: job, state: state, active: state.hasActiveRecording,
                    folder: state.recordingFolder, openProject: state.showRecordings)
          }.onChange(of: editor || files.showingLive) { _, showing in
            if showing { state.showRecordings?() }
          }
        } else {
          CaptureDeck(state: state, height: g.size.height, stacked: false)
        }
      } else {
        HStack(spacing: 0) {
          if !layout.compact && !editor && (!files.projectFocus || files.multi || files.showingLive || files.current == nil) {
            VStack(spacing: 0) {
              if !files.multi {
                RecorderControls(state: state, wave: g.size.height < 725 ? 16 : 28)
                  .frame(maxHeight: max(240, g.size.height - (state.hasActiveRecording ? 188 : 159)))
                  .fixedSize(horizontal: false, vertical: true)
              }
              Library(m: files, job: job, state: state, active: state.hasActiveRecording,
                      folder: state.recordingFolder)
            }.frame(width: layout.sidebar)
              .background(LinearGradient(colors: [.blue.opacity(0.055), .cyan.opacity(0.08), .indigo.opacity(0.12)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
              .background(Color(nsColor: .windowBackgroundColor))
            ColumnHandle(preferred: $sidebarWidth, width: layout.sidebar, bounds: layout.sidebarBounds, thickness: 10)
          }
          VStack(spacing: 0) {
            WorkspaceBar(state: state, job: job, files: files, movie: files.movieJob, editor: editor)
            Divider()
            if files.showingLive {
              LiveTracksPane(meeting: state.conference, state: state, back: true)
            } else if editor {
              DetailPane(job: job, files: files)
            } else if files.multi {
              ContentUnavailableView("Выберите проекты", systemImage: "checklist",
                description: Text("Отметьте записи слева, чтобы объединить их или переместить в Корзину."))
            } else if let clip = files.current {
              ProjectOverview(clip: clip, files: files, job: job).id(clip.id)
            } else {
              ContentUnavailableView("Проекты", systemImage: "waveform",
                description: Text("Выберите проект слева, начните запись или импортируйте файл."))
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .textBackgroundColor))
        }
      }
    }
  }

  var body: some View {
    GeometryReader { area in
      workspaceWithDialogs.environment(\.workspaceSize, area.size)
    }
  }

  private var workspaceWithDialogs: some View {
    VStack(spacing: 0) {
      if !job.exportedVideos.isEmpty {
        HStack {
          Text("Сохранено видео без звука · \(job.exportedVideos.count)").lineLimit(2)
          Spacer(minLength: 0)
          Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting(job.exportedVideos) }.actionStyle()
          Button { job.exportedVideos = [] } label: {
            Image(systemName: "xmark")
          }.actionStyle(icon: true).accessibilityLabel("Закрыть")
        }.padding(10)
        Divider()
      }
      if let work = job.importing {
        ImportStatus(job: work)
        Divider()
      }
      content
    }.overlay(
      RoundedRectangle(cornerRadius: 20).strokeBorder(
        state.dropping ? Color.accentColor : .clear, lineWidth: 3
      ).allowsHitTesting(false)
    )
    .onDrop(of: [.fileURL], isTargeted: $state.dropping) { items in
      guard job.canImport, !items.isEmpty else { return false }
      Task { @MainActor in
        var urls = [URL]()
        for item in items {
          let data: Data? = await withCheckedContinuation { continuation in
            item.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
              continuation.resume(returning: data)
            }
          }
          if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
            urls.append(url)
          }
        }
        state.hideLibrary = false
        state.showRecordings?()
        job.importFiles(urls, in: state.recordingFolder.url, adding: files.multi)
      }
      return true
    }
    .sheet(item: $files.renaming) { clip in
      ProjectRenameSheet(clip:clip,files:files,job:job)
    }
    .sheet(isPresented:$files.migrationSheet,onDismiss:{ files.migrationTarget = nil }) {
      MigrationSheet(files:files,job:job,folder:state.recordingFolder.url)
    }
    .sheet(item: $job.importReview) { review in
      ImportReviewSheet(review: review, job: job)
    }
    // The library may disappear when a completed merge opens the editor.
    .sheet(item: $files.pendingTrash) { plan in
      TrashDialog(plan: plan, files: files, job: job)
    }
    .alert(
      "Записи",
      isPresented: Binding(get: { files.problem != nil }, set: { if !$0 { files.problem = nil } })
    ) {
      Button("OK", role: .cancel) { files.problem = nil }
    } message: {
      Text(files.problem ?? "")
    }
    .alert(
      "VoXcribe",
      isPresented: Binding(
        get: { state.problem != nil || job.problem != nil },
        set: {
          if !$0 {
            state.problem = nil
            job.problem = nil
          }
        })
    ) {
      Button("OK", role: .cancel) {
        state.problem = nil
        job.problem = nil
      }
    } message: {
      Text(state.problem ?? job.problem ?? "")
    }
  }
}

private struct CaptureDeck: View {
  @ObservedObject var state: Session
  let height: CGFloat
  let stacked: Bool
  private var controls: some View {
    let meeting = state.conference.anyAvailable
    let offer = state.meetingOffer
    let regularHeight: CGFloat = meeting ? (state.conference.telemostAvailable && state.conference.options.available ? 825 : 710) : 570
    let small = stacked || height < regularHeight
    let compactRows = small || (offer != nil && height < 790)
    let tight = !stacked && height < 545
    let spacing: CGFloat = tight ? 7 : small ? 10 : 14
    let wave: CGFloat = {
      if stacked { return offer == nil ? min(40, 24 + (height - 760) / 16) : 16 }
      let available = height - (offer == nil ? 0 : 160)
      if compactRows { return max(14, min(64, (available - (meeting ? 465 : 354)) / 2.5)) }
      return min(105, 42 + (available - regularHeight) * 0.24)
    }()
    return VStack(spacing: spacing) {
      TimerDisplay(state: state, small: small)
        .overlay(alignment: .topLeading) { RecorderSizeButton(compact: $state.recorderSidebarCompact) }
        .overlay(alignment: .topTrailing) { RecorderWidgetButton(state: state) }
      if let offer { MeetingOffer(state: state, room: offer) }
      if state.recovery != nil && state.phase == .idle {
        Button("Восстановить незавершённую запись") { state.recover() }.actionStyle()
      }
      SourcePanel(state: state, filter: state.appFilter, meeting: state.conference, compact: compactRows, wave: wave)
      if meeting {
        MeetingControls(meeting: state.conference, state: state, compact: compactRows)
      }
    }
    .disabled(state.asking || state.busy || state.pendingAutoStop != nil)
    .padding(.horizontal, stacked || tight ? 16 : 22)
    .padding(.top, tight ? 10 : small ? 16 : 22)
    .padding(.bottom, tight ? 10 : 16)
    .fixedSize(horizontal: false, vertical: true)
  }

  var body: some View {
    VStack(spacing: 0) {
      if stacked {
        controls
      } else {
        ViewThatFits(in: .vertical) {
          VStack(spacing: 0) {
            controls
            AppFooter().padding(.horizontal, 22).padding(.bottom, 12)
          }
          ScrollView { controls }
        }
      }
    }
      .frame(maxWidth: 620)
      .frame(maxWidth: .infinity, maxHeight: stacked ? nil : .infinity, alignment: .top)
      .background {
        ZStack {
          Color(nsColor: .windowBackgroundColor)
          LinearGradient(
            colors: [
              Color.blue.opacity(0.045), Color.cyan.opacity(0.105), Color.indigo.opacity(0.115),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
          RadialGradient(
            colors: [Color.purple.opacity(0.1), .clear], center: .bottomTrailing, startRadius: 1,
            endRadius: 290)
        }.ignoresSafeArea()
      }
  }
}
