import AVFoundation
import SwiftUI

struct MovieStatus: View {
  @ObservedObject var job: MovieJob
  var body: some View {
    if job.busy || job.output != nil || job.problem != nil {
      VStack(alignment: .leading, spacing: 5) {
        if job.busy {
          HStack {
            Label(job.cancelling ? "Отменяем…" : "Сборка видео", systemImage: "film").fontWeight(.medium)
            Spacer()
            ElapsedTime(time: job.clock)
            Text("\(job.percent)%").monospacedDigit()
            Button("Отменить") { job.cancel() }.actionStyle().disabled(job.cancelling)
          }
          ProgressView(value: Double(job.percent), total: 100)
        } else {
          HStack(spacing: 6) {
            if let file = job.output {
              Label("Готово", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
              Spacer(minLength: 0)
              Button("Открыть") { NSWorkspace.shared.open(file) }.actionStyle()
              Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                .actionStyle().help(file.path)
            } else if let problem = job.problem {
              Label(problem, systemImage: "exclamationmark.triangle").lineLimit(3).help(problem)
              Spacer(minLength: 0)
            }
            Button { job.dismiss() } label: { Image(systemName: "xmark") }
              .actionStyle(icon: true).accessibilityLabel("Закрыть сообщение")
          }
        }
      }.font(.callout).controlSize(.small).padding(9)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12)).padding(.vertical, 4)
    }
  }
}

struct MovieScreen: NSViewRepresentable {
  let player: AVPlayer
  final class Screen: NSView {
    let video = AVPlayerLayer()
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      video.videoGravity = .resizeAspect
      layer?.addSublayer(video)
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      video.frame = bounds
      CATransaction.commit()
    }
  }
  func makeNSView(context: Context) -> Screen { Screen(frame: .zero) }
  func updateNSView(_ view: Screen, context: Context) { view.video.player = player }
  static func dismantleNSView(_ view: Screen, coordinator: ()) { view.video.player = nil }
}

private func movieTime(_ value: Double) -> String {
  let text = clockText(value)
  return value >= 3600 ? text : String(text.suffix(5))
}

private func preciseTime(_ value: Double) -> String {
  let n = Int((value * 100).rounded())
  return movieTime(Double(n / 100)) + String(format: ",%02d", n % 100)
}

struct MoviePane: View {
  @AppStorage("movieInspectorWidth") private var preferred = 0.0
  @ObservedObject var editor: MovieEditor
  @ObservedObject var job: MovieJob
  let files: Recordings

  var body: some View {
    GeometryReader { area in
      let narrow = area.size.width < 640
      let short = area.size.height < 490
      VStack(spacing: short ? 5 : 10) {
        if let project = editor.project {
          let wide = area.size.width >= 930
          let bounds = 332...max(332, min(560, area.size.width - 598))
          let inspectorWidth = bounds.fit(preferred, fallback: min(398, area.size.width * 0.31))
          if wide {
            HStack(alignment: .top, spacing: 0) {
              VStack(alignment: .leading, spacing: 9) {
                preview(project, viewWidth: area.size.width - inspectorWidth - 37,
                        heightAvailable: area.size.height, wide: true)
                Text("Источники видео").font(.headline)
                sources(project, narrow: true)
              }
              ColumnHandle(preferred: $preferred, width: inspectorWidth, bounds: bounds, trailing: true, thickness: 37)
              VStack(alignment: .leading, spacing: 10) {
                HStack {
                  Text("Оформление").font(.title3.bold())
                  Spacer()
                  captions
                }
                MovieAppearance(editor: editor, narrow: true)
              }.frame(width: inspectorWidth)
            }
          } else {
            preview(project, viewWidth: area.size.width, heightAvailable: area.size.height, wide: false)
            HStack(spacing: 8) {
              Picker("Панель видео", selection: $editor.appearance) {
                Text("Источники").tag(false)
                Text("Оформление").tag(true)
              }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 250)
              Spacer(minLength: 0)
              captions
              if !narrow {
                let count = editor.presentation.extraTracks.count + 1
                Text("Аудио · \(count)" + (editor.style.subtitles == .off ? "" : "  ·  " + editor.style.subtitles.rawValue))
                  .font(.callout).foregroundStyle(.secondary)
              }
            }
            if editor.appearance {
              MovieAppearance(editor: editor, narrow: narrow)
            } else {
              sources(project, narrow: narrow)
            }
          }
          Divider()
          let layout = area.size.width < 480 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))
          layout {
            HStack(spacing: 6) {
              Picker("Разрешение", selection: $editor.selection.height) {
                Text("1080p").tag(1080)
                Text("720p").tag(720)
              }.labelsHidden().frame(width: 92)
              Picker("Частота кадров", selection: $editor.selection.fps) {
                ForEach([5, 15, 30], id: \.self) { Text("\($0) кадр/с").tag($0) }
              }.labelsHidden().frame(width: 100)
            }
            HStack(spacing: 6) {
              MovieCompressionButton(editor: editor, duration: project.media.duration)
              Spacer(minLength: 0)
              Button("Сохранить MP4…") {
                guard let movie = editor.snapshot() else { return }
                editor.playback.pause()
                job.save(movie, original: editor.url, hasEdits: files.hasAudioEdits(editor.url))
              }.actionStyle(.blue).fixedSize()
                .disabled(!editor.ready || job.busy || editor.loading)
            }
          }.controlSize(short ? .regular : .large)
        } else if editor.loading {
          ProgressView("Читаем фрагменты…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          Spacer()
          Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
          Text(editor.problem ?? "Видео недоступно.").multilineTextAlignment(.center)
          fileActions
          Spacer()
        }
      }.padding(.vertical, short ? 5 : 12)
    }
    .task { await editor.load() }
    .onDisappear { editor.playback.pause() }
  }

  @ViewBuilder private var captions: some View {
    if editor.style.subtitles == .embedded || editor.style.subtitles == .srt {
      Button { editor.showCC.toggle() } label: {
        Image(systemName: editor.showCC ? "captions.bubble.fill" : "captions.bubble")
          .foregroundStyle(editor.showCC ? Color.accentColor : .primary)
      }.actionStyle(icon: true).help("Показать или скрыть субтитры в предпросмотре")
        .accessibilityLabel("Субтитры в предпросмотре")
    }
  }

  @ViewBuilder private func preview(_ project: MovieProject, viewWidth: CGFloat, heightAvailable: CGFloat, wide: Bool) -> some View {
    let narrow = viewWidth < 675
    let short = heightAvailable < 490
    HStack(spacing: 8) {
      let layouts = Picker("Компоновка", selection: $editor.selection.layout) {
        ForEach(MovieLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden()
      if narrow {
        layouts.pickerStyle(.menu).frame(maxWidth: 210)
      } else {
        layouts.pickerStyle(.segmented).frame(width: 460)
      }
      Spacer(minLength: 0)
      Button { editor.choosingSound.toggle() } label: {
        Label(soundTitle(project, narrow: narrow), systemImage: "speaker.wave.2")
      }.actionStyle().fixedSize().help("Выбрать звук для видео").workspacePopover(isPresented: $editor.choosingSound) {
        MovieSound(editor: editor, project: project)
      }
    }.controlSize(narrow ? .small : .regular)
    let reserve: CGFloat = wide ? (short ? 234 : 305) : editor.appearance ? (short ? 305 : 445) : (short ? 262 : 324)
    let height = min(viewWidth * 9 / 16, max(100, min(heightAvailable * (wide ? 0.56 : 0.48),
      heightAvailable - reserve)))
    ZStack {
      Color(red: 0.08, green: 0.11, blue: 0.17)
      if editor.movie != nil {
        let rect = editor.style.videoRect(in: CGSize(width: height * 16 / 9, height: height))
        MovieScreen(player: editor.playback.player)
          .frame(width: rect.width, height: rect.height)
          .position(x: rect.midX, y: rect.midY)
        if editor.style.draws || editor.showCC {
          MovieOverlayPreview(player: editor.playback, editor: editor)
        }
      } else if editor.loading {
        ProgressView().controlSize(.small).colorScheme(.dark)
      } else if let problem = editor.problem {
        Text(problem).font(.callout).foregroundStyle(.white).padding(10)
          .multilineTextAlignment(.center).help(problem)
      }
    }.frame(width: height * 16 / 9, height: height)
      .clipShape(RoundedRectangle(cornerRadius: short ? 8 : 13))
      .frame(maxWidth: .infinity)
    MovieTransport(player: editor.playback, duration: project.media.duration,
      gaps: editor.timeline?.gaps ?? [], ready: editor.movie != nil, narrow: narrow)
    Divider()
  }

  private func soundTitle(_ project: MovieProject, narrow: Bool) -> String {
    switch editor.selection.sound {
    case .all: return narrow ? "Звук" : "Все голоса"
    case .backup: return "Резерв"
    case .individual: return "Голоса · \(project.soundTracks(editor.selection).count)"
    }
  }

  private var fileActions: some View {
    HStack {
      Button("Открыть папку") {
        NSWorkspace.shared.activateFileViewerSelecting([editor.url])
      }.actionStyle()
      Button("Повторить") { Task { await editor.reload() } }.actionStyle()
    }
  }

  private func sources(_ project: MovieProject, narrow: Bool) -> some View {
    let index = Dictionary(uniqueKeysWithValues: project.lanes.map { ($0.id, $0) })
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        if !editor.selection.enabled.isDisjoint(with: project.lanes.filter { $0.kind == .tab }.map(\.id)) {
          Label("В кадре будет всё содержимое вкладки, включая чат.", systemImage: "eye")
            .font(.callout).foregroundStyle(.secondary)
        }
        if editor.selection.enabled.count == 4 {
          Text("Выбрано 4 из 4. Чтобы добавить источник, отключите другой.")
            .font(.callout).foregroundStyle(.secondary)
        }
        let failed = project.parts.filter { $0.issue != nil }.count
        if failed > 0 || job.problem != nil {
          HStack {
            if failed > 0 {
              Label("Недоступно фрагментов: \(failed)", systemImage: "exclamationmark.triangle")
                .font(.callout)
            }
            Spacer(minLength: 0)
            Button { NSWorkspace.shared.activateFileViewerSelecting([editor.url]) } label: {
              Image(systemName: "folder")
            }.actionStyle(icon: true).help("Открыть папку")
            Button("Проверить снова") { Task { await editor.reload() } }.actionStyle()
          }.controlSize(.small)
        }
        ForEach(editor.selection.order, id: \.self) { id in
          if let lane = index[id] {
            MovieLane(editor: editor, lane: lane, duration: project.media.duration, narrow: narrow)
          }
        }
      }.padding(.trailing, 8).padding(.vertical, 3)
    }.scrollBounceBehavior(.basedOnSize)
  }
}

private struct MovieTransport: View {
  @ObservedObject var player: MoviePlayer
  let duration: Double
  let gaps: [Range<Double>]
  let ready: Bool
  let narrow: Bool
  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 10) {
        Button { player.toggle() } label: {
          Image(systemName: player.playing ? "pause.fill" : "play.fill")
        }.actionStyle(.blue, icon: true)
          .accessibilityLabel(player.playing ? "Пауза" : "Воспроизвести")
        Text(movieTime(player.seconds)).monospacedDigit().font(.headline)
        Slider(value: Binding(get: { player.seconds }, set: player.seek), in: 0...duration)
          .accessibilityLabel("Позиция в видео")
        Text(movieTime(duration)).monospacedDigit().foregroundStyle(.secondary)
        if !gaps.isEmpty && ready {
          Button {
            if let next = gaps.first(where: { $0.lowerBound > player.seconds + 0.001 }) ?? gaps.first {
              player.seek(next.lowerBound)
            }
          } label: {
            let total = gaps.reduce(0.0) { $0 + $1.upperBound - $1.lowerBound }
            Label((narrow ? "" : "К пропуску · ") + (total < 1 ? "< 1 с" : movieTime(total)),
              systemImage: "video.slash")
          }.actionStyle().controlSize(.small).help("К пропуску · общее время без изображения")
            .accessibilityLabel("К следующему пропуску видео")
        }
      }.disabled(!ready)
      if let error = player.issue {
        Text(error).font(.callout).foregroundStyle(.red).lineLimit(2).help(error)
      }
    }
  }
}

private struct MovieLane: View {
  @ObservedObject var editor: MovieEditor
  let lane: MovieProject.Lane
  let duration: Double
  let narrow: Bool
  private var selected: Bool { editor.selection.enabled.contains(lane.id) }
  private var open: Bool { editor.expanded.contains(lane.id) }
  private var tint: Color {
    switch lane.kind {
    case .screen: .blue
    case .tab: .teal
    case .speaker: .purple
    case .mine: .orange
    case .cameras: .indigo
    }
  }

  var body: some View {
    let pos = editor.selection.order.firstIndex(of: lane.id) ?? 0
    let intervals = lane.intervals.filter { !editor.selection.excluded.contains($0.id) }
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 7) {
        Toggle(lane.name, isOn: Binding(get: { selected }, set: { on in
          if on { editor.selection.enabled.insert(lane.id) }
          else { editor.selection.enabled.remove(lane.id) }
        })).labelsHidden().toggleStyle(.checkbox)
          .disabled(lane.intervals.isEmpty || (!selected && editor.selection.enabled.count >= 4))
        Button {
          if open { editor.expanded.remove(lane.id) } else { editor.expanded.insert(lane.id) }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 10)
            VStack(alignment: .leading, spacing: 2) {
              Text(lane.name).fontWeight(.medium).lineLimit(2)
              Text("Фрагментов: \(lane.parts.count)  ·  " + movieTime(MovieTimeline.coverage(intervals)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if lane.parts.contains(where: { $0.issue != nil }) {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Показать или скрыть фрагменты")
        if !narrow { timeline(intervals).frame(height: 28) }
        ForEach([-1, 1], id: \.self) { shift in
          Button {
            editor.selection.order.swapAt(pos, pos + shift)
          } label: { Image(systemName: shift < 0 ? "chevron.up" : "chevron.down") }
            .actionStyle(icon: true).controlSize(.small)
            .disabled(!editor.selection.order.indices.contains(pos + shift))
            .accessibilityLabel(shift < 0 ? "Выше" : "Ниже")
        }
      }
      if narrow { timeline(intervals).frame(height: 18) }
      if open {
        Divider()
        ForEach(lane.parts) { part in
          HStack(alignment: .top) {
            Toggle(part.url.lastPathComponent, isOn: Binding(
              get: { !editor.selection.excluded.contains(part.id) },
              set: { on in
                if on { editor.selection.excluded.remove(part.id) }
                else { editor.selection.excluded.insert(part.id) }
              })).toggleStyle(.checkbox).labelsHidden().disabled(part.issue != nil)
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: part.url.lastPathComponent).fixedSize(horizontal: false, vertical: true)
              if let range = part.interval?.range {
                Text(preciseTime(range.lowerBound) + " – " + preciseTime(range.upperBound)
                  + "  ·  \(Int(part.size.width)) × \(Int(part.size.height))")
                  .monospacedDigit().foregroundStyle(.secondary)
              } else if let reason = part.issue {
                Text(reason).foregroundStyle(.secondary)
              }
            }.font(.callout).textSelection(.enabled)
          }.padding(.leading, 16)
        }
      }
    }.padding(10)
      .background(selected ? tint.opacity(0.08) : Color.primary.opacity(0.035),
        in: RoundedRectangle(cornerRadius: 12))
  }

  private func timeline(_ spans: [MovieTimeline.Interval]) -> some View {
    MovieStrip(player: editor.playback, intervals: spans, duration: duration,
      tint: tint.opacity(selected ? 0.85 : 0.28))
  }
}

private struct MovieStrip: View {
  @ObservedObject var player: MoviePlayer
  let intervals: [MovieTimeline.Interval]
  let duration: Double
  let tint: Color
  var body: some View {
    GeometryReader { box in
      let width = box.size.width
      ZStack(alignment: .leading) {
        Capsule().fill(.secondary.opacity(0.12)).frame(height: 10)
        ForEach(intervals, id: \.id) { part in
          let range = part.range
          let size = width * (range.upperBound - range.lowerBound) / duration
          RoundedRectangle(cornerRadius: 3).fill(tint).frame(width: max(1, size), height: 10)
            .offset(x: width * range.lowerBound / duration)
        }
        Rectangle().fill(.primary).frame(width: 1.5).offset(x: width * player.seconds / duration)
      }.contentShape(Rectangle()).onTapGesture { point in
        player.seek(duration * point.x / max(1, width))
      }
    }
  }
}

private func movieRate(_ kbps: Int) -> String {
  String(format: "%.1f", Double(kbps) / 1000).replacingOccurrences(of: ".", with: ",") + " Мбит/с"
}

private struct MovieCompressionButton: View {
  @ObservedObject var editor: MovieEditor
  let duration: Double

  var body: some View {
    let options = editor.style.encoding
    let choice = editor.selection
    let kbps = options.videoKbps(height: choice.height, fps: choice.fps)
    let tracks = 1 + editor.presentation.extraTracks.count
    let size = "≈ " + bytesText(options.estimatedBytes(duration: duration, height: choice.height,
      fps: choice.fps, audioTracks: tracks))
    let summary = options.codec.rawValue + " · " + movieRate(kbps)
    Button { editor.choosingCompression.toggle() } label: {
      HStack(spacing: 7) {
        Image(systemName: "slider.horizontal.3")
        ViewThatFits(in: .horizontal) {
          Text("Сжатие · \(summary) · \(size)").fixedSize()
          Text("Сжатие · \(size)").fixedSize()
          Text(size).fixedSize()
          Text("Сжатие").fixedSize()
        }
      }
    }.actionStyle().help("Настроить сжатие · " + summary + " · " + size)
      .accessibilityLabel("Настройки сжатия MP4, " + summary + ", " + size)
      .workspacePopover(isPresented: $editor.choosingCompression) {
        MovieCompression(editor: editor, duration: duration)
      }
  }
}

private struct MovieCompression: View {
  @ObservedObject var editor: MovieEditor
  let duration: Double

  var body: some View {
    let options = editor.style.encoding
    let choice = editor.selection
    let rate = options.videoKbps(height: choice.height, fps: choice.fps)
    let tracks = 1 + editor.presentation.extraTracks.count
    let estimate = options.estimatedBytes(duration: duration, height: choice.height, fps: choice.fps,
      audioTracks: tracks)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Сжатие MP4").font(.headline)
        Spacer()
        Text("≈ " + bytesText(estimate)).font(.headline).monospacedDigit().foregroundStyle(Color.accentColor)
      }
      Picker("Кодек", selection: $editor.style.encoding.codec) {
        ForEach(MovieEncoding.Codec.allCases, id: \.self) { codec in
          Text(codec.rawValue).tag(codec)
        }
      }.pickerStyle(.segmented)
      Text(options.codec == .h264 ? "Для большинства устройств и браузеров." :
        "Для плееров с поддержкой H.265. В готовых режимах битрейт ниже.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Divider()
      Picker("Качество", selection: Binding(get: { options.preset }, set: { preset in
        if preset == .manual { editor.style.encoding.manualKbps = rate }
        editor.style.encoding.preset = preset
      })) {
        ForEach(MovieEncoding.Preset.allCases, id: \.self) { preset in
          Text(preset.rawValue).tag(preset)
        }
      }
      VStack(spacing: 4) {
        HStack {
          Text("Битрейт видео")
          Spacer()
          Text(movieRate(rate)).monospacedDigit()
          Stepper("Битрейт видео", value: Binding(get: { rate }, set: setRate),
            in: MovieEncoding.manualRange, step: 100).labelsHidden().controlSize(.small)
        }
        let limits = MovieEncoding.manualRange
        Slider(value: Binding(get: { Double(rate) }, set: { setRate(Int(($0 / 100).rounded()) * 100) }),
          in: Double(limits.lowerBound)...Double(limits.upperBound))
          .accessibilityLabel("Битрейт видео").accessibilityValue(movieRate(rate))
        HStack {
          Text("Меньше файл")
          Spacer()
          Text("Больше деталей")
        }.font(.caption).foregroundStyle(.secondary)
      }
      Divider()
      Picker("Звук AAC", selection: $editor.style.encoding.audioKbps) {
        ForEach([64, 96, 128], id: \.self) { value in
          Text("\(value) кбит/с").tag(value)
        }
      }
      Text("Аудиодорожек в MP4 — \(tracks). Битрейт указан для каждой.").font(.caption).foregroundStyle(.secondary)
      Divider()
      Text("Оценка для \(choice.height)p при \(choice.fps) кадр/с. Размер зависит от движения и детализации изображения.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Сбросить") { editor.style.encoding = MovieEncoding() }
          .buttonStyle(.link).disabled(options == MovieEncoding())
        Spacer()
        Button("Готово") { editor.choosingCompression = false }.actionStyle(.blue)
      }
    }.frame(width: 320).padding(16).controlSize(.regular)
  }

  private func setRate(_ kbps: Int) {
    var options = editor.style.encoding
    options.manualKbps = kbps
    options.preset = .manual
    editor.style.encoding = options
  }
}

private struct MovieSound: View {
  @ObservedObject var editor: MovieEditor
  let project: MovieProject
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Звук в видео").font(.headline)
      Picker("Звук", selection: $editor.selection.sound) {
        Text("Все голоса").tag(MovieSelection.Sound.all)
        Text("Выбрать голоса").tag(MovieSelection.Sound.individual)
        if project.backup != nil {
          Text("Системный звук · резерв").tag(MovieSelection.Sound.backup)
        }
      }.labelsHidden().pickerStyle(.radioGroup)
      if editor.selection.sound == .individual {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(project.voices) { track in
              Toggle(project.media.label(for: track), isOn: Binding(
                get: { editor.selection.voices.contains(track.id) }, set: { value in
                  if value { editor.selection.voices.insert(track.id) }
                  else { editor.selection.voices.remove(track.id) }
                })).toggleStyle(.checkbox)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: min(220, CGFloat(project.voices.count * 26)))
      } else if editor.selection.sound == .backup {
        Text("В резервной записи могут быть уведомления и звуки других приложений.")
          .font(.callout).foregroundStyle(.secondary)
      }
    }.frame(width: 248, alignment: .leading).padding(16)
  }
}

private struct MovieOverlayPreview: View {
  @ViewState private var titleOrigin: CGPoint?
  @ViewState private var resizeOrigin: CGRect?
  @ViewState private var hoveringTitle = false

  private func handle(_ rect: CGRect, frameWidth: CGFloat, left: Bool) -> some View {
    RoundedRectangle(cornerRadius: 2)
      .fill(Color.white).frame(width: 4, height: 16).shadow(radius: 2)
      .opacity(hoveringTitle || resizeOrigin != nil ? 1 : 0)
      .frame(width: 14, height: max(18, rect.height * frameWidth * 9 / 16))
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
        let base = resizeOrigin ?? rect
        resizeOrigin = base
        editor.style.title = MovieHeading.resize(editor.style, from: base, left: left,
          delta: drag.translation.width / max(1, frameWidth))
      }.onEnded { _ in resizeOrigin = nil })
  }

  @ObservedObject var player: MoviePlayer
  @ObservedObject var editor: MovieEditor

  var body: some View {
    GeometryReader { box in
      let content = editor.presentation
      if let frame = content.preview(at: player.seconds, cc: editor.showCC) {
        Image(decorative: frame.image, scale: 1).resizable().contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
            guard !content.style.sideChat, let bounds = frame.bounds else { return }
            let origin = editor.dragOrigin ?? editor.style.position
            editor.dragOrigin = origin
            let x = origin.x + drag.translation.width / max(1, box.size.width * (1200 / 1280 - bounds.width))
            let y = origin.y + drag.translation.height / max(1, box.size.height * (660 / 720 - bounds.height))
            editor.style.position = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
          }.onEnded { _ in editor.dragOrigin = nil })
        if content.style.title.enabled, let heading = content.heading {
          let layout = heading.layout(content.style)
          let rect = layout.bounds
          Color.clear.frame(width: rect.width * box.size.width, height: rect.height * box.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
              let origin = titleOrigin ?? editor.style.title.position
              titleOrigin = origin
              let x = origin.x + drag.translation.width / max(1, box.size.width * layout.travel.width)
              let y = origin.y + drag.translation.height / max(1, box.size.height * layout.travel.height)
              editor.style.title.position = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
            }.onEnded { _ in titleOrigin = nil })
            .overlay(alignment: .leading) { handle(rect, frameWidth: box.size.width, left: true) }
            .overlay(alignment: .trailing) { handle(rect, frameWidth: box.size.width, left: false) }
            .onHover { hoveringTitle = $0 }
            .help("Перетащите плашку, чтобы переместить её, или потяните за край, чтобы изменить ширину.")
            .position(x: rect.midX * box.size.width, y: rect.midY * box.size.height)
        }
      }
    }
  }
}

private struct MovieAppearance: View {
  @ObservedObject var editor: MovieEditor
  let narrow: Bool
  private var style: MovieStyle { editor.style }

  var body: some View {
    ScrollView {
      let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
      layout {
        VStack(alignment: .leading, spacing: 11) {
          HStack {
            Label("В кадре", systemImage: "square.2.layers.3d").font(.headline)
            Spacer()
            if let moment = editor.exampleTime {
              Button("К первой реплике") {
                editor.playback.seek(moment)
              }.buttonStyle(.link).controlSize(.small).disabled(!editor.ready)
            }
          }
          Picker("В кадре", selection: Binding(get: { style.overlay }, set: { mode in
            guard mode != .chat || editor.canUseText else { return }
            editor.style.overlay = mode
            if mode == .chat {
              if style.subtitles == .burned { editor.style.subtitles = .off }
              editor.showCC = false
            }
          })) {
            ForEach(MovieStyle.Overlay.allCases, id: \.self) { option in
              Text(option.rawValue).tag(option).disabled(option == .chat && !editor.canUseText)
            }
          }.pickerStyle(.segmented).labelsHidden()
          if style.overlay == .chat {
            Picker("Расположение чата", selection: $editor.style.chatPlacement) {
              ForEach(MovieStyle.ChatPlacement.allCases, id: \.self) { placement in
                Text(placement.rawValue).tag(placement)
              }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
          }
          if style.overlay != .off {
            let wave = Toggle("Волна голоса", isOn: $editor.style.wave).toggleStyle(.switch).controlSize(.small)
            if style.sideChat {
              HStack(spacing: 16) {
                wave.frame(maxWidth: .infinity, alignment: .leading)
                adjustment("Ширина чата", value: $editor.style.chatWidth, range: MovieStyle.chatWidthRange)
                  .help("Доля ширины кадра, которую занимает чат")
              }
              VStack(spacing: 3) {
                adjustment("Перекрытие видео", value: $editor.style.chatOverlap, range: 0...1)
                  .help("Какая часть ширины чата располагается поверх видео. Пропорции изображения сохраняются.")
                HStack {
                  Text("Рядом с видео")
                  Spacer()
                  Text("Поверх видео")
                }.font(.caption).foregroundStyle(.secondary)
              }
            } else {
              HStack(spacing: 12) {
                anchors($editor.style.position).help("Можно перетащить блок на видео")
                VStack(alignment: .leading, spacing: 6) {
                  wave
                  if style.overlay == .chat {
                    Stepper("После реплики · \(style.holdSeconds) с", value: $editor.style.holdSeconds, in: 0...30)
                      .monospacedDigit().controlSize(.small)
                      .help("Сколько секунд показывать текст после окончания реплики. На видео видно до трёх реплик.")
                  } else {
                    Text("Положение можно менять прямо на видео.").font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }
            HStack(alignment: .bottom, spacing: 16) {
              adjustment("Прозрачность фона", value: $editor.style.transparency, range: 0...1)
              adjustment("Масштаб", value: $editor.style.scale, range: MovieStyle.scaleRange)
            }
            if editor.analyzing {
              HStack { ProgressView().controlSize(.small); Text("Анализируем голоса…") }
            }
            if let issue = editor.audioIssue { Text(issue).foregroundStyle(.red) }
            else if style.overlay == .speakers && !editor.analyzing && editor.exampleTime == nil {
              Text("В выбранных дорожках нет активного звука.").foregroundStyle(.orange)
            }
            if style.overlay == .speakers {
              Text("Плашки появляются, когда на дорожках есть звук.")
                .font(.callout).foregroundStyle(.secondary)
            }
          } else {
            Text("Плашки и чат становятся частью изображения.").font(.callout).foregroundStyle(.secondary)
          }
          Divider()
          Toggle(isOn: $editor.style.title.enabled) {
            Label("Название и дата", systemImage: "text.rectangle")
              .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
          }.toggleStyle(.switch)
          if style.title.enabled, let heading = editor.project?.heading {
            titleControls(heading)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if narrow { Divider() }
        VStack(alignment: .leading, spacing: 10) {
          Label("Субтитры", systemImage: "captions.bubble").font(.headline)
          if !editor.versions.isEmpty || editor.pinnedText != nil {
            Menu {
              Button("Как в чате") { editor.chooseVersion(nil) }
              Divider()
              ForEach(editor.versions,id:\.self) { url in
                Button { editor.chooseVersion(url) } label: {
                  if url == editor.pinnedText { Label(url.lastPathComponent,systemImage:"checkmark") }
                  else { Text(url.lastPathComponent) }
                }
              }
            } label: {
              Text("Версия · " + (editor.pinnedText?.lastPathComponent ?? "Как в чате")).lineLimit(1).truncationMode(.middle)
            }.help("Текст для чата и субтитров в этом видео")
          }
          if editor.canUseText {
            if style.overlay == .chat || style.subtitles == .burned {
              Picker("Подсветка",selection:Binding(get:{style.highlight ?? "Слово"}, set:{editor.style.highlight = $0})) {
                ForEach(["Выкл.","Фраза","Слово"],id:\.self) { Text($0) }
              }
              if !editor.captions.lines.contains(where: { !$0.words.isEmpty }) {
                Text("Без меток слов выделяется фраза.").font(.caption).foregroundStyle(.secondary)
              }
            }
            Picker("Субтитры", selection: Binding(get: { style.subtitles }, set: { format in
              editor.style.subtitles = format
              editor.showCC = style.overlay != .chat && (format == .embedded || format == .srt)
            })) {
              ForEach(MovieStyle.Subtitles.allCases, id: \.self) { option in
                if option != .burned || style.overlay != .chat {
                  Text(option.rawValue).tag(option)
                }
              }
            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
            if style.subtitles != .off {
              Toggle("Имена в субтитрах", isOn: $editor.style.names)
              Text(style.subtitles == .burned ? "Текст всегда виден в кадре." :
                style.subtitles == .srt ? "Отдельный файл рядом с MP4." : "Отключаемая текстовая дорожка в MP4.")
                .font(.callout).foregroundStyle(.secondary)
            }
            if let file = editor.transcript {
              Text("Сохранённая версия · \(file.lastPathComponent)").lineLimit(2)
                .truncationMode(.middle).font(.caption).foregroundStyle(.secondary).help(file.path)
            }
          } else {
            Text(editor.textIssue ?? (editor.selection.sound == .backup ?
              "Для чата и субтитров выберите голоса вместо резерва." :
              "Для чата и субтитров нужна сохранённая расшифровка выбранных голосов с метками времени."))
              .foregroundStyle(.secondary).font(.callout)
          }
          Divider()
          Label("Звук в MP4", systemImage: "speaker.wave.2").font(.headline)
          Toggle("Отдельные дорожки", isOn: Binding(
            get: { editor.canSeparate && style.separate },
            set: { editor.style.separate = $0 }
          ))
            .toggleStyle(.switch).controlSize(.small).disabled(!editor.canSeparate)
          Text(!editor.canSeparate ? "Выберите минимум два голоса." :
            style.separate ? "Общий микс по умолчанию и по дорожке на каждый выбранный голос." :
            "Одна дорожка с общим миксом.")
            .font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.vertical, 5).padding(.horizontal, 4)
    }
  }

  private func titleControls(_ heading: MovieHeading) -> some View {
    let title = $editor.style.title
    let format = title.format
    let current = style.title.format
    let custom = $editor.titleOverride.enabled
    return VStack(alignment: .leading, spacing: 12) {
      Picker("Название", selection: custom) {
        Text("Исходное").tag(false)
        Text("Своё").tag(true)
      }.pickerStyle(.segmented)
      if custom.wrappedValue {
        TextField("Название для видео", text: Binding(get: { editor.titleOverride.text },
          set: { editor.titleOverride.text = String($0.prefix(512)) }), axis: .vertical)
          .lineLimit(2...5)
          .help("Подпись сохранится для этой записи. Название проекта не изменится.")
      } else {
        Text(heading.name).font(.callout).lineLimit(2).help(heading.name)
      }
      HStack(spacing: 16) {
        Toggle("Иконка", isOn: format.icon)
        Toggle("Дата", isOn: format.date)
        Toggle("Время", isOn: format.time)
      }.toggleStyle(.checkbox)
      Picker("Ширина", selection: format.automatic) {
        Text("Авто").tag(true)
        Text("Вручную").tag(false)
      }.pickerStyle(.segmented)
      adjustment(current.automatic ? "Максимальная ширина" : "Ширина плашки",
                 value: format.width, range: MovieTitleFormat.widthRange)
      if style.sideChat && current.width > 1 - style.chatWidth {
        Text("Чат ограничивает ширину до \(Int(((1 - style.chatWidth) * 100).rounded())) % кадра.")
          .font(.callout).foregroundStyle(.secondary)
      }
      Picker("Длинное название", selection: format.overflow) {
        ForEach(MovieTitleFormat.Overflow.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      if current.overflow == .wrap {
        Picker("Максимум строк", selection: format.lines) {
          ForEach(1...3, id: \.self) { Text(String($0)).tag($0) }
        }.pickerStyle(.segmented)
      }
      Picker("Многоточие", selection: format.cut) {
        ForEach(MovieTitleFormat.Cut.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      adjustment("Масштаб плашки", value: format.scale, range: MovieTitleFormat.scaleRange)
      adjustment("Прозрачность фона", value: title.transparency, range: 0...1)
      HStack(spacing: 12) {
        anchors(title.position).accessibilityLabel("Положение названия и даты")
        Text("Перетаскивайте плашку в кадре. Потяните за левый или правый край, чтобы изменить ширину.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }.controlSize(.regular)
  }

  private func anchors(_ position: Binding<CGPoint>) -> some View {
    Grid(horizontalSpacing: 2, verticalSpacing: 2) {
      ForEach(0..<3) { row in
        GridRow {
          ForEach(0..<3) { col in
            let point = CGPoint(x: Double(col) / 2, y: Double(row) / 2)
            let selected = position.wrappedValue == point
            Button { position.wrappedValue = point } label: {
              Circle().fill(selected ? Color.accentColor : Color.secondary.opacity(0.42))
                .frame(width: selected ? 11 : 7, height: selected ? 11 : 7)
                .frame(width: 25, height: 18).contentShape(Rectangle())
            }.buttonStyle(.plain)
              .accessibilityLabel(["Слева", "По центру", "Справа"][col] + " " + ["вверху", "посередине", "внизу"][row])
              .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }
    }.padding(4).background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
  }

  private func adjustment(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
    VStack(spacing: 2) {
      HStack {
        Text(title)
        Spacer()
        Text("\(Int((value.wrappedValue * 100).rounded())) %").monospacedDigit().foregroundStyle(.secondary)
      }
      Slider(value: Binding(get: { value.wrappedValue }, set: {
        value.wrappedValue = ($0 * 100).rounded() / 100
      }), in: range).controlSize(.small).accessibilityLabel(title)
        .accessibilityValue("\(Int((value.wrappedValue * 100).rounded())) %")
    }
  }
}
