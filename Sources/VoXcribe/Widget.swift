import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct TimerDisplay: View {
  @ObservedObject var state: Session
  var small = false
  private var statusColor: Color {
    switch state.phase {
    case .recording: return state.waiting ? .orange : .red
    case .paused: return .orange
    case .complete: return .green
    case .idle: return state.sources.contains(true) ? .teal : .secondary
    default: return .blue
    }
  }
  var body: some View {
    VStack(spacing: 5) {
      HStack(spacing: 7) {
        Circle().fill(statusColor).frame(width: 8, height: 8)
        ElapsedTime(time: state.processing).font(.callout)
        Text(state.status).lineLimit(1).font(.system(size: 13, weight: .medium)).foregroundStyle(
          .secondary)
      }
      Text(clockText(state.elapsed))
        .font(.system(size: small ? 34 : 55, weight: .medium, design: .rounded)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.75)
        .accessibilityLabel("Длительность " + clockText(state.elapsed))
        .padding(.horizontal, small ? 36 : 42)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
          if state.capturing {
            Button { state.perform(state.recordingCommand) } label: {
              Image(systemName: state.recordingCommand.symbol)
            }.actionStyle(icon: true).controlSize(.large)
              .disabled(!state.allows(state.recordingCommand))
              .accessibilityLabel(state.recordingCommand.title).help(state.recordingCommand.title)
          }
        }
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
  var small = false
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
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).controlSize(.small)
      .fixedSize(horizontal: false, vertical: true).help(route.title)
  }

  var body: some View {
    let color: Color = enabled ? tint : .secondary
    VStack(spacing: small ? 4 : 9) {
      HStack(spacing: 10) {
        Image(systemName: mic ? "mic.fill" : "speaker.wave.2.fill")
          .font(.system(size: 16, weight: .medium)).foregroundStyle(color)
          .frame(width: 34, height: 34).background(color.opacity(0.115), in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if !mic && state.meetingContext {
              Text("Резерв").font(.caption).foregroundStyle(.secondary)
            }
            if mic && enabled && state.automatic && state.phase == .recording {
              Text(state.noiseDB.map { "Фон \($0 < 0 ? "−" : "")\(abs($0)) дБFS" } ?? "Замер фона…")
                .font(.system(size: 11)).foregroundStyle(
                  .secondary
                )
                .lineLimit(1).help(
                  "Оценка фонового шума микрофона относительно максимального цифрового уровня")
            }
          }
          if state.meetingContext && mic {
            Text("Микрофон конференции").font(.caption).foregroundStyle(.secondary)
          } else {
            devices.disabled(state.meetingRecording)
          }
        }.layoutPriority(1).frame(maxWidth: .infinity, alignment: .leading)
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
        .labelsHidden().toggleStyle(.switch).tint(tint).accessibilityLabel(name)
        .disabled(
          state.meetingRecording
            || (!state.meetingContext && route.devices.isEmpty && !enabled))
      }
      SignalView(
        bars: state.meters.waveforms[index].bars, tint: color, name: name, height: height,
        waitingForSystemAudio: !mic && state.meters.waitingForSystemAudio
      ).opacity(enabled ? 1 : 0.52)
    }.padding(.horizontal, small ? 12 : 17).padding(.vertical, small ? 8 : 13).controlSurface(translucent: true)
  }
}

private struct SpeechControls: View {
  @ObservedObject var state: Session
  @ObservedObject var filter: AppFilter
  @AppStorage("stopAfter") private var seconds = 30
  var detail: String {
    if state.conference.room != nil {
      if state.speechSuspended { return "Ожидание речи возобновится после встречи" }
      return state.meetingContext ? "Обычная запись доступна после выхода из комнаты" : "Завершите запись для перехода к встрече"
    }
    if state.manualContinuation { return "Запись продолжится до нажатия «Стоп»" }
    if state.capturing && !state.automatic { return "Ручная запись" }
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
    return "Пауза без речи · " + String(seconds) + " с"
  }
  let compact: Bool
  var body: some View {
    VStack(spacing: 8) {
      RecordingPill(
        state: state, compact: compact, meeting: false, automatic: state.automatic,
        canToggle: state.conference.room == nil
          && (state.automatic || state.manualContinuation || state.allows(.start)),
        canStart: state.allows(.start), toggle: state.toggleAuto,
        start: { state.perform(.start) })
      HStack(spacing: 5) {
        ElapsedTime(time: state.autoProcessing).font(.caption)
        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle).help(detail)
      }
    }
  }
}

struct RecordingPill: View {
  @ObservedObject var state: Session
  let compact: Bool
  let meeting: Bool
  let automatic: Bool
  let canToggle: Bool
  let canStart: Bool
  let toggle: (Bool) -> Void
  let start: () -> Void

  private var running: Bool { state.capturing && state.meetingRecording == meeting }
  private var stop: Bool { running && !state.waiting }
  private var autoTitle: String { meeting ? "Автозапись при входе в Jitsi Meet" : "Автозапись по речи" }
  private var actionTitle: String {
    if meeting { return stop ? "Завершить запись встречи" : "Записать встречу" }
    return stop ? "Завершить запись" : "Начать обычную запись"
  }

  var body: some View {
    let height: CGFloat = compact ? 36 : 48
    GeometryReader { bounds in
      let half = bounds.size.width / 2
      HStack(spacing: 0) {
        Button { toggle(!automatic) } label: {
          Label("Автозапись", systemImage: automatic ? "checkmark" : "waveform")
        }
        .buttonStyle(Segment(width: half, height: height, active: automatic))
        .disabled(!canToggle)
        .accessibilityLabel(autoTitle)
        .accessibilityValue(automatic ? "Включена" : "Выключена")
        .help(automatic ? (stop ? "Выключить автозапись и продолжить запись" : "Выключить автозапись") : autoTitle)
        Button {
          if stop { state.perform(.stop) } else { start() }
        } label: {
          Label(stop ? "Стоп" : "Запись", systemImage: stop ? "stop.fill" : "record.circle")
        }
        .buttonStyle(Segment(width: half, height: height, active: true, stop: stop))
        .disabled(stop ? !state.allows(.stop) : !canStart)
        .accessibilityLabel(actionTitle).help(actionTitle)
      }
      .overlay { Rectangle().fill(.primary.opacity(0.16)).frame(width: 1).allowsHitTesting(false) }
      .clipShape(Capsule())
      .background { Capsule().fill(.regularMaterial) }
      .overlay(Capsule().strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false))
    }.frame(height: height)
  }

  private struct Segment: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let width: CGFloat
    let height: CGFloat
    let active: Bool
    var stop = false
    func makeBody(configuration: Configuration) -> some View {
      let tint: Color = stop ? .red : .accentColor
      return configuration.label
        .font(.system(size: height < 40 ? 13 : 14, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal, 5).frame(width: width, height: height)
        .foregroundStyle(!enabled ? Color.secondary : active ? .white : tint)
        .background {
          Rectangle().fill(enabled ? tint.opacity(active ? 1 : 0.09) : Color.secondary.opacity(0.08))
        }
        .overlay(Color.black.opacity(configuration.isPressed ? 0.12 : 0))
        .contentShape(Rectangle())
    }
  }
}

struct Widget: View {
  static let breakpoint = WorkspaceLayout.pairWidth
  @AppStorage("stackWhenWide") private var stackWhenWide = false
  @ObservedObject var files: Recordings
  @ObservedObject var state: Session
  @ObservedObject var job: Transcription
  init(state: Session) {
    self.state = state
    self.files = state.recordings
    self.job = state.transcription
  }
  private func library(narrow: Bool, choice: Bool = false) -> some View {
    Library(
      m: files, job: job, state: state, active: state.hasActiveRecording,
      folder: state.recordingFolder, narrow: narrow, choice: choice)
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
      let layout = WorkspaceLayout(
        size: g.size, compact: state.hideLibrary, stackWhenWide: stackWhenWide)
      let detail = !files.multi && (files.showingLive || job.showing || files.editing != nil)
      let alongside = layout.persistentDetail
      HStack(spacing: 0) {
        let stacked = layout.mode == .stacked && !state.showingSettings
        if !state.showingSettings {
          VStack(spacing: 0) {
            CaptureDeck(state: state, height: g.size.height, stacked: stacked)
              .fixedSize(horizontal: false, vertical: stacked)
            if stacked {
              Divider()
              library(narrow: true, choice: layout.allowsChoice)
            }
          }.frame(width: layout.captureWidth)
        }
        if state.showingSettings {
          SettingsView(
            meeting: state.conference, folder: state.recordingFolder, filter: state.appFilter,
            transcription: job,
            recordingStatus: (state.capturing || state.busy)
              ? state.status + " · " + clockText(state.elapsed) : nil
          ) { state.showingSettings = false }
        } else {
          if layout.mode == .triple || (layout.mode == .pair && !detail) {
            library(narrow: alongside, choice: layout.allowsChoice).frame(
              width: layout.libraryWidth
            )
            .overlay(alignment: .leading) { Divider() }
          }
          if alongside || (layout.mode == .pair && detail) {
            Group {
              if files.showingLive {
                LiveTracksPane(meeting: state.conference, state: state, back: !alongside)
              } else {
                DetailPane(job: job, files: files, back: !alongside)
              }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .leading) { Divider() }
          }
        }
      }
      .onChange(of: state.hasActiveRecording) { _, active in
        if active && alongside && !state.meetingRecording && state.mayPreviewTracks {
          job.showLive()
        }
      }
      .onChange(of: alongside, initial: true) { _, now in
        if now && !job.showing && files.editing == nil { job.revealSelected() }
      }
      .onChange(of: files.current?.id) { _, _ in
        if alongside && !files.multi { job.revealSelected() }
      }
      .onChange(of: job.showing || files.editing != nil) { _, active in
        if alongside && !active && !files.multi && !files.deleting && !files.exporting
          && files.current != nil && job.problem == nil
        {
          job.revealSelected()
        }
      }
      .onChange(of: files.multi) { _, multi in
        if !multi && (alongside || job.displayedURL != nil) { job.revealSelected() }
      }
      .onChange(of: files.deleting || files.merging || files.exporting) { _, busy in
        if !busy && alongside { job.revealSelected() }
      }
    }
  }

  var body: some View {
    content.overlay(
      RoundedRectangle(cornerRadius: 20).strokeBorder(
        state.dropping ? Color.accentColor : .clear, lineWidth: 3
      ).allowsHitTesting(false)
    )
    .onDrop(of: [.fileURL], isTargeted: $state.dropping) { items in
      guard ![Phase.running, .preparing].contains(job.phase), let first = items.first else {
        return false
      }
      first.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
        if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
          DispatchQueue.main.async {
            state.hideLibrary = false
            state.showRecordings?()
            job.open(url)
          }
        }
      }
      return true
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
      Button("OK") {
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
  var body: some View {
    let meeting = state.conference.options.available
    let small = stacked || height < (meeting ? 650 : 545)
    let tight = !stacked && height < 545
    let spacing: CGFloat = tight ? 7 : small ? 10 : 14
    let wave: CGFloat = {
      if stacked { return min(40, 24 + (height - 760) / 16) }
      if small {
        let reserved: CGFloat = meeting ? 442 : 346
        return max(14, min(74, 20 + (height - reserved) / 4))
      }
      return min(118, 48 + (height - 578) * 0.25) - (meeting ? 29 : 0)
    }()
    VStack(spacing: spacing) {
      TimerDisplay(state: state, small: small)
      ForEach(0...1, id: \.self) { i in
        SourceRow(state: state, index: i, height: wave, small: small)
      }
      if state.recovery != nil && state.phase == .idle {
        Button("Восстановить незавершённую запись") { state.recover() }.actionStyle()
      }
      SpeechControls(state: state, filter: state.appFilter, compact: small)
      if meeting {
        Divider().padding(.vertical, tight ? 5 : 8)
        MeetingControls(meeting: state.conference, state: state, compact: small)
      }
    }.disabled(state.asking || state.busy)
      .padding(.horizontal, stacked ? 16 : 22)
      .padding(.top, tight ? 10 : small ? 16 : 22)
      .padding(.bottom, tight ? 10 : 16)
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
