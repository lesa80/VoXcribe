import SwiftUI

struct ProjectPlayer: View {
  let clip: Clip
  @ObservedObject var files: Recordings
  @ObservedObject var clock: TranscriptPlayhead
  @ViewState private var peaks = [CGFloat]()
  static let cache = NSCache<NSString, NSArray>()

  private static func waveform(_ url: URL) async throws -> [CGFloat] {
    let media = try await Media(url)
    let track = media.tracks.first { $0.label == MeetingLabel.mix || $0.label == "Микс" } ?? media.tracks[0]
    return try await waveform(media, track)
  }

  nonisolated static func waveform(_ media: Media, _ track: Track) async throws -> [CGFloat] {
    let reader = try PCMReader(media, track, sampleRate: 8000)
    var values = [Float](repeating: 0, count: 256)
    while let block = try await reader.packet() {
      try Task.checkCancellation()
      let start = reader.packetTime
      for (offset, sample) in block.enumerated() {
        let t = start + Double(offset) / 8000
        let index = Int(max(0, min(255, 256 * t / media.duration)))
        values[index] = max(values[index], abs(sample))
      }
    }
    let peak = max(0.001, values.max() ?? 0)
    return values.map { CGFloat(sqrt($0 / peak)) }
  }

  private var waveformKey: String {
    "\(clip.id.path)|\(clip.fileSize ?? 0)|\(clip.date.timeIntervalSince1970)"
  }
  var showFollow = false
  private var playing: Bool { files.playing == clip.id }
  private var seconds: Double { min(clip.seconds, clock.drag ?? clock.position(clip.id)) }
  private func stamp(_ value: Double) -> String {
    String(clockText(value).suffix(clip.seconds >= 3600 ? 8 : 5))
  }
  private func skip(_ delta: Double) {
    files.seek(clip.id, to: max(0, min(clip.seconds, seconds + delta)))
  }
  private var transport: some View {
    HStack(spacing: 8) {
      Button { skip(-5) } label: { Image(systemName: "gobackward.5").frame(width: 24, height: 28) }
        .help("Назад на 5 секунд").accessibilityLabel("Назад на 5 секунд")
      Button { files.play(clip.id) } label: {
        Image(systemName: playing ? "pause.fill" : "play.fill").foregroundStyle(.white)
          .frame(width: 32, height: 32).background(Color.accentColor, in: Circle())
      }.help(playing ? "Пауза" : "Слушать").accessibilityLabel(playing ? "Пауза" : "Слушать")
      Button { skip(5) } label: { Image(systemName: "goforward.5").frame(width: 24, height: 28) }
        .help("Вперёд на 5 секунд").accessibilityLabel("Вперёд на 5 секунд")
    }.font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
  }
  var body: some View {
    let position = seconds
    HStack(spacing: 10) {
      transport
      GeometryReader { g in
        Canvas { context, size in
          let pitch = size.width / 128
          let fill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [.cyan, .blue, .purple]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
          for i in 0..<128 {
            let level = peaks.isEmpty ? 0 : max(peaks[2*i], peaks[2*i+1])
            let h = max(2, level * size.height)
            let rect = CGRect(x: CGFloat(i) * pitch, y: (size.height - h) / 2, width: min(3, pitch * 0.72), height: h)
            context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: fill)
          }
          let x = size.width * min(1, position / max(clip.seconds, 0.01))
          if x > 0 {
            context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .foreground)
          }
        }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
          clock.drag = clip.seconds * max(0, min(1, drag.location.x / max(1, g.size.width)))
        }.onEnded { drag in
          clock.drag = nil
          files.seek(clip.id, to: clip.seconds * max(0, min(1, drag.location.x / max(1, g.size.width))))
        })
        .accessibilityLabel("Позиция воспроизведения").accessibilityValue(clockText(position))
        .accessibilityAdjustableAction { direction in
          files.seek(clip.id, to: min(clip.seconds, max(0, position + (direction == .increment ? 5 : -5))))
        }
      }.frame(height: 42)
      Text(stamp(position) + " / " + stamp(clip.seconds))
        .font(.callout.monospacedDigit()).fixedSize()
      PlayerOptions(files: files, clock: clock, focus: clock.focus, showFollow: showFollow)
    }.onDisappear { clock.drag = nil }
    .task(id: waveformKey) {
      peaks = []
      let key = waveformKey as NSString
      if let cached = Self.cache.object(forKey: key) as? [CGFloat] { peaks = cached; return }
      let url = clip.id
      let task = Task.detached(priority: .utility) { try await Self.waveform(url) }
      if let value = try? await withTaskCancellationHandler(operation: { try await task.value },
        onCancel: { task.cancel() }), !Task.isCancelled {
        peaks = value
        Self.cache.countLimit = 40
        Self.cache.setObject(value as NSArray, forKey: key)
      }
    }
  }
}

private struct PlayerOptions: View {
  @ObservedObject var files: Recordings
  @ObservedObject var clock: TranscriptPlayhead
  @ObservedObject var focus: TranscriptFocus
  let showFollow: Bool
  var body: some View {
    HStack(spacing: 6) {
      Menu {
        ForEach([Float(0.5),0.75,1,1.25,1.5,1.75,2], id: \.self) { rate in
          Button {
            files.setSpeed(rate)
          } label: {
            if rate == clock.speed { Label(rate.formatted() + "×", systemImage: "checkmark") }
            else { Text(verbatim: rate.formatted() + "×") }
          }
        }
      } label: { Text(verbatim: clock.speed.formatted() + "×").monospacedDigit() }
        .menuStyle(.button).menuIndicator(.hidden).actionStyle().help("Скорость воспроизведения")
      if showFollow {
        Button {
          if focus.following { focus.suspend() } else { focus.follow() }
        } label: {
          Image(systemName: "scope")
        }.actionStyle(focus.following ? .accentColor : nil, icon: true)
          .help(focus.following ? "Отключить автопрокрутку" : "Следить за воспроизведением")
          .accessibilityLabel("Автопрокрутка").accessibilityValue(focus.following ? "Вкл." : "Выкл.")
      }
    }
  }
}
