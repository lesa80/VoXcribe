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

private struct MovieScreen: NSViewRepresentable {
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
  @ObservedObject var editor: MovieEditor
  @ObservedObject var job: MovieJob
  let files: Recordings

  var body: some View {
    GeometryReader { area in
      let narrow = area.size.width < 640
      let short = area.size.height < 490
      VStack(spacing: short ? 5 : 10) {
        if let project = editor.project {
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
            }.actionStyle().fixedSize().help("Выбрать звук для видео").popover(isPresented: $editor.choosingSound) {
              MovieSound(editor: editor, project: project)
            }
          }.controlSize(narrow ? .small : .regular)
          let height = min(area.size.width * 9 / 16, max(80, min(area.size.height * 0.48,
            area.size.height - (short ? 230 : 292))))
          ZStack {
            Color(red: 0.08, green: 0.11, blue: 0.17)
            if editor.movie != nil {
              MovieScreen(player: editor.playback.player)
            } else if editor.loading {
              ProgressView().controlSize(.small).colorScheme(.dark)
            } else if let problem = editor.problem {
              Text(problem).font(.callout).foregroundStyle(.white).padding(10)
                .multilineTextAlignment(.center).help(problem)
            }
          }.frame(width: height * 16 / 9, height: height)
            .clipShape(RoundedRectangle(cornerRadius: short ? 8 : 13))
          MovieTransport(player: editor.playback, duration: project.media.duration,
            gaps: editor.timeline?.gaps ?? [], ready: editor.movie != nil, narrow: narrow)
          Divider()
          sources(project, narrow: narrow)
          Divider()
          HStack(spacing: 6) {
            Picker("Разрешение", selection: $editor.selection.height) {
              Text("1080p").tag(1080)
              Text("720p").tag(720)
            }.labelsHidden().frame(width: 92)
            Picker("Частота кадров", selection: $editor.selection.fps) {
              ForEach([5, 15, 30], id: \.self) { Text("\($0) кадр/с").tag($0) }
            }.labelsHidden().frame(width: 100)
            Spacer(minLength: 0)
            Button("Сохранить MP4…") {
              guard let movie = editor.movie else { return }
              editor.playback.pause()
              job.save(movie, original: editor.url, hasEdits: files.hasAudioEdits(editor.url))
            }.actionStyle(.blue).fixedSize()
              .disabled(editor.movie == nil || job.busy || editor.loading)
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
