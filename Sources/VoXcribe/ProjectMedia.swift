import SwiftUI
import AVFoundation

struct ProjectAudio: View {
  let clip: Clip
  let media: Media
  @ObservedObject var files: Recordings
  let job: Transcription
  @ViewState private var peaks = [Int: [CGFloat]]()
  @ViewState private var failed = Set<Int>()

  var body: some View {
    MaterialSplit(title: "Аудиофайлы") { _ in
      VStack(alignment: .leading, spacing: 10) {
        let size = clip.fileSize.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        MaterialCard(title: clip.name, detail: "\(clip.ext) · \(durationText(media.duration))\(size)\nДорожек · \(media.tracks.count)",
                     symbol: "waveform", color: .blue, selected: true)
        Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.id]) }.actionStyle()
      }
    } content: {
      HStack {
        Text("Дорожки файла").font(.title3.bold()).lineLimit(1)
        Spacer()
        Button("Монтаж аудио") { job.showAudio(clip) }.actionStyle(.accentColor).fixedSize()
      }.frame(minHeight: 34)
      ScrollView {
        LazyVStack(spacing: 12) {
          ForEach(media.tracks) { track in
            let name = media.label(for: track)
            let color = voiceColor(track: track.id, name: name, media: media)
            VStack(alignment: .leading, spacing: 7) {
              HStack {
                Image(systemName: track.label.hasPrefix(MeetingLabel.prefix) ? "person.circle.fill" : "waveform")
                  .font(.title3).foregroundStyle(color)
                Text(name).font(.headline)
                Spacer()
                Text("Дорожка \(track.id + 1)").foregroundStyle(.secondary)
              }
              if let samples = peaks[track.id] {
                MediaStrip(files: files, clock: files.playhead, file: clip.id, duration: media.duration,
                           color: color, samples: samples).frame(height: 46)
              } else if failed.contains(track.id) {
                Text("Не удалось прочитать дорожку").foregroundStyle(.orange)
              } else { ProgressView().controlSize(.small).frame(height: 46) }
            }.padding(12).background(color.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
          }
        }.padding(.trailing, 5)
      }
    }.task(id: clip.id) {
      // Limit long recordings to one decoder at a time. Keep only envelope peaks.
      for track in media.tracks {
        guard !Task.isCancelled else { return }
        let key = "track|\(clip.id.path)|\(clip.fileSize ?? 0)|\(clip.date.timeIntervalSince1970)|\(track.id)" as NSString
        if let value = ProjectPlayer.cache.object(forKey: key) as? [CGFloat] {
          peaks[track.id] = value
          continue
        }
        do {
          let value = try await ProjectPlayer.waveform(media, track)
          try Task.checkCancellation()
          ProjectPlayer.cache.setObject(value as NSArray, forKey: key)
          peaks[track.id] = value
        } catch { if !Task.isCancelled { failed.insert(track.id) } }
      }
    }
  }
}

private struct MediaStrip: View {
  let files: Recordings
  @ObservedObject var clock: TranscriptPlayhead
  let file: URL
  let duration: Double
  let color: Color
  var samples = [CGFloat]()
  var intervals = [MovieTimeline.Interval]()
  private var time: Double { clock.drag ?? clock.position(file) }
  var body: some View {
    GeometryReader { area in
      Canvas { ctx, size in
        let scale = size.width / max(duration, 0.001)
        if samples.isEmpty {
          ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5), with: .color(.secondary.opacity(0.14)))
          for item in intervals {
            let start = item.range.lowerBound * scale
            let w = max(1, item.range.upperBound * scale - start)
            let r = CGRect(x: start, y: 0, width: w, height: size.height)
            ctx.fill(Path(roundedRect: r, cornerRadius: min(5, w/2)), with: .color(color.opacity(item.range.contains(time) ? 1 : 0.55)))
          }
        } else {
          let pitch = size.width / CGFloat(samples.count)
          for (i, amplitude) in samples.enumerated() {
            let h = max(1.5, amplitude * size.height)
            let bar = CGRect(x: CGFloat(i)*pitch, y: (size.height-h)/2, width: max(1, pitch*0.72), height: h)
            ctx.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(color))
          }
        }
        let x = max(0, min(time * scale, size.width-2))
        ctx.fill(Path(CGRect(x:x,y:0,width:2,height:size.height)), with: .foreground)
      }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0)
        .onChanged { clock.drag = max(0, min(1, $0.location.x / max(1,area.size.width))) * duration }
        .onEnded {
          clock.drag = nil
          files.seek(file, to: max(0, min(1, $0.location.x / max(1,area.size.width))) * duration)
        })
        .accessibilityLabel("Шкала встречи").accessibilityValue(clockText(time))
        .accessibilityAdjustableAction { direction in
          files.seek(file, to: min(duration, max(0, time + (direction == .increment ? 5 : -5))))
        }
    }.onDisappear { clock.drag = nil }
  }
}

struct ProjectVideo: View {
  let file: URL
  @ObservedObject var files: Recordings
  @ObservedObject var clock: TranscriptPlayhead
  @ViewState private var lanes = [MovieProject.Lane]()
  @ViewState private var media: Media?
  @ViewState private var issue: String?
  @ViewState private var player = AVPlayer()
  @ViewState private var current: Int?
  @ViewState private var reload = 0

  private var lane: MovieProject.Lane? { lanes.first { $0.id == files.projectLane } ?? lanes.first }
  private var position: Double { clock.position(file) }
  private var part: MovieProject.Part? { lane?.parts.first { $0.interval?.range.contains(position) == true } }

  var body: some View {
    Group {
      if let issue {
        ContentUnavailableView {
          Label("Видео недоступно", systemImage: "video.slash")
        } description: { Text(issue) } actions: {
          Button("Проверить снова") { reload += 1 }.actionStyle()
        }
      } else if let media, let lane {
        MaterialSplit(title: "Источники") { close in
          ScrollView {
            LazyVStack(spacing: 9) {
              ForEach(lanes) { source in
                let live = source.intervals.contains { $0.range.contains(position) }
                let total = source.intervals.reduce(0.0) { $0 + ($1.range.upperBound - $1.range.lowerBound) }
                let color = source.participantTrack.map { voiceColor(track: $0, name: source.name, media: media) } ?? .purple
                Button { files.projectLane = source.id; close() } label: {
                  MaterialCard(title: source.name, detail: "Фрагментов · \(source.parts.count) · \(durationText(total))" + (live ? "\nВ кадре" : ""),
                    symbol: source.kind == .screen ? "display" : "video", color: color, selected: lane.id == source.id)
                }.buttonStyle(.plain)
              }
            }
          }
        } content: {
          HStack {
            Text(lane.name).font(.title3.bold()).lineLimit(2).help(lane.name)
            Spacer()
            let ready = ScreenMovie.movieURL(file)
            if files.hasArtifact(ready, for: file) {
              Menu {
                Button("Открыть MP4 со звуком") { NSWorkspace.shared.open(ready) }
                Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([ready]) }
              } label: { Label("MP4", systemImage: "film") }.fixedSize()
            }
            Button("Монтаж видео") { files.showMovie(file) }.actionStyle(.accentColor)
              .fixedSize().disabled(files.videoFor != file)
          }.frame(minHeight: 34)
          ZStack {
            Color.black
            MovieScreen(player: player)
            if part == nil {
              Color.black
              VStack(spacing: 10) {
                Text(lane.intervals.isEmpty ? "Нет доступных фрагментов" : "Здесь нет видео").foregroundStyle(.white)
                if let next = lane.intervals.map(\.range.lowerBound).sorted().first(where: { $0 > position }) {
                  Button("К следующему · " + clockText(next)) { files.seek(file, to: next) }.actionStyle(.blue)
                } else if let last = lane.intervals.map(\.range.lowerBound).max() {
                  Button("К последнему фрагменту") { files.seek(file, to: last) }.actionStyle(.blue)
                }
              }
            }
          }.clipShape(RoundedRectangle(cornerRadius: 12)).frame(minHeight: 75, maxHeight: .infinity)
          MediaStrip(files: files, clock: clock, file: file, duration: media.duration, color: .purple,
                     intervals: lane.intervals).frame(height: 22)
          HStack {
            Text("00:00")
            Spacer()
            Text("Видео на шкале встречи")
            Spacer()
            Text(durationText(media.duration))
          }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          ScrollView {
            LazyVStack(spacing: 4) {
              ForEach(lane.parts) { fragment in
                if let range = fragment.interval?.range {
                  Button { files.seek(file, to: range.lowerBound) } label: {
                    Label(clockText(range.lowerBound) + " – " + clockText(range.upperBound), systemImage: "video")
                      .monospacedDigit().frame(maxWidth: .infinity, alignment: .leading).padding(7)
                      .background(Color.purple.opacity(part?.id == fragment.id ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 8))
                  }.buttonStyle(.plain).help(fragment.url.lastPathComponent)
                } else if let issue = fragment.issue {
                  HStack {
                    Text(issue).foregroundStyle(.orange).lineLimit(2).help(fragment.url.path)
                    Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.actionStyle()
                    Button("Проверить") { reload += 1 }.actionStyle()
                  }
                }
              }
            }
          }.frame(height: min(90, CGFloat(lane.parts.count) * 42))
        }
        .onChange(of: position, initial: true) { _, _ in sync() }
        .onChange(of: lane.id) { _, _ in sync() }
        .onChange(of: files.playing) { _, _ in sync() }
        .onChange(of: clock.speed) { _, _ in sync() }
        .onDisappear {
          player.pause()
          player.replaceCurrentItem(with: nil)
          current = nil
        }
      } else { ProgressView("Читаем видео…") }
    }.task(id: reload) {
      issue = nil
      guard await MovieProject.videoCount(file) > 0 else {
        issue = "В этом проекте нет видео."
        return
      }
      do {
        let value = try await MovieProject.load(file)
        guard !Task.isCancelled else { return }
        media = value.media
        lanes = value.lanes
        if !lanes.contains(where: { $0.id == files.projectLane }) {
          files.projectLane = lanes.first { $0.intervals.contains { $0.range.contains(position) } }?.id
            ?? lanes.first(where: { !$0.intervals.isEmpty })?.id
        }
        if lanes.isEmpty { issue = "Нет доступных видеофрагментов." }
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
  }

  // Only the shared audio player owns the clock. A silent video follows its source time.
  private func sync() {
    guard let part, let asset = part.asset, let interval = part.interval else {
      if current != nil {
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = nil
      }
      return
    }
    let changed = current != part.id
    if changed {
      player.isMuted = true
      let item = AVPlayerItem(asset: asset)
      if let selected = part.track, part.url == file, lanes.count > 1 {
        for track in item.tracks where track.assetTrack?.mediaType == .video {
          track.isEnabled = track.assetTrack?.trackID == selected.trackID
        }
      }
      player.replaceCurrentItem(with: item)
      current = part.id
    }
    let time = position - interval.range.lowerBound + part.sourceStart
    let rate = files.playing == file ? clock.speed : 0
    if changed || rate == 0 || abs(player.currentTime().seconds - time) > 0.25 {
      player.seek(to: CMTime(seconds: time, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    if player.rate != rate { player.rate = rate }
  }
}
