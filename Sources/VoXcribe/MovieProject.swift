import AVFoundation
import Foundation

enum MovieLayout: String, CaseIterable {
  case auto = "Авто", inset = "Картинка в картинке", grid = "Сетка"
  var limit: Int { self == .auto ? 1 : (self == .inset ? 2 : 4) }
}

struct MovieSelection: Equatable {
  enum Sound { case all, individual, backup }
  var order: [Int]
  var enabled: Set<Int>
  var excluded = Set<Int>()
  var layout = MovieLayout.auto
  var sound = Sound.all
  var voices: Set<Int>
  var height = 1080
  var fps = 30
}

struct MovieTimeline {
  struct Interval: Equatable {
    let id: Int
    let lane: Int
    let range: Range<Double>
  }
  struct Shot {
    var range: Range<Double>
    let images: [Int]
  }
  let shots: [Shot]
  let gaps: [Range<Double>]
  var missing: Double { gaps.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

  // Sweep once over clip boundaries, irrespective of duration or output frame rate.
  init(_ intervals: [Interval], duration: Double, selection: MovieSelection) {
    let order = selection.order.filter { selection.enabled.contains($0) }.prefix(4)
    let active = intervals.filter { order.contains($0.lane) && !selection.excluded.contains($0.id) }
    let starts = Dictionary(grouping: active) { $0.range.lowerBound }
    let ends = Dictionary(grouping: active) { $0.range.upperBound }
    let times = Set(starts.keys).union(ends.keys).union([0, duration]).sorted()
    var lanes = [Int: [Interval]]()
    var result = [Shot]()
    for (time, next) in zip(times, times.dropFirst()) {
      for clip in ends[time] ?? [] { lanes[clip.lane]?.removeAll { $0.id == clip.id } }
      for clip in (starts[time] ?? []).sorted(by: { $0.id < $1.id }) {
        lanes[clip.lane, default: []].append(clip)
      }
      let shown = Array(order.compactMap { lanes[$0]?.last?.id }.prefix(selection.layout.limit))
      if let last = result.last, last.images == shown {
        result[result.count - 1].range = last.range.lowerBound..<next
      } else {
        result.append(Shot(range: time..<next, images: shown))
      }
    }
    shots = result
    gaps = result.filter { $0.images.isEmpty }.map(\.range)
  }

  static func coverage(_ intervals: [Interval]) -> Double {
    var end = 0.0, total = 0.0
    for item in intervals.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
      total += max(0, item.range.upperBound - max(end, item.range.lowerBound))
      end = max(end, item.range.upperBound)
    }
    return total
  }
}

struct MovieProject {
  struct Part: Identifiable {
    let id: Int
    let url: URL
    let interval: MovieTimeline.Interval?
    let asset: AVURLAsset?
    let track: AVAssetTrack?
    let size: CGSize
    let transform: CGAffineTransform
    let stamp: RecordingTrash.File?
    let issue: String?
    let sourceStart: Double
  }
  struct Lane: Identifiable {
    let id: Int
    let kind: VideoSource
    let name: String
    var parts: [Part] = []
    var intervals: [MovieTimeline.Interval] { parts.compactMap(\.interval) }
  }
  private struct Journal: Decodable {
    let videoClips: [VideoClip]?
    let participantTracks: [String: String]?
  }

  let media: Media
  let audioFile: RecordingTrash.File
  let journalFile: RecordingTrash.File
  let lanes: [Lane]
  let parts: [Part]
  let card: MovieCard
  var voices: [Track] {
    media.tracks.filter { $0.label != MeetingLabel.mix && $0.label != MeetingLabel.backup }
  }
  var backup: Track? { media.tracks.first { $0.label == MeetingLabel.backup } }
  func soundTracks(_ choice: MovieSelection) -> [Track] {
    switch choice.sound {
    case .backup: return [backup].compactMap { $0 }
    case .individual: return voices.filter { choice.voices.contains($0.id) }
    case .all:
      if let mix = media.tracks.first(where: { $0.label == MeetingLabel.mix }) { return [mix] }
      return voices
    }
  }
  var initial: MovieSelection {
    var choice = MovieSelection(order: lanes.map(\.id),
      enabled: Set(lanes.filter { ($0.kind == .screen || $0.kind == .speaker) && !$0.intervals.isEmpty }
        .prefix(4).map(\.id)), voices: Set(voices.map(\.id)))
    choice.excluded = Set(parts.filter { $0.issue != nil }.map(\.id))
    return choice
  }
  func timeline(_ choice: MovieSelection) -> MovieTimeline {
    MovieTimeline(parts.compactMap(\.interval), duration: media.duration, selection: choice)
  }

  static func hasVideo(_ url: URL) -> Bool {
    guard url.pathExtension.lowercased() == "m4a",
      let data = try? readJournal(url) else { return false }
    return data.videoClips?.isEmpty == false
  }

  private static func readJournal(_ audio: URL) throws -> Journal {
    let url = Export.journalURL(for: audio)
    guard let file = try? RecordingTrash.File(url), file.size <= 64 * 1024 * 1024,
      let journal = try? JSONDecoder().decode(Journal.self, from: Data(contentsOf: url)) else {
      throw Failure("Журнал встречи отсутствует или повреждён. Для синхронизации нужен исходный файл .jitsi.json.")
    }
    return journal
  }

  static func load(_ url: URL) async throws -> MovieProject {
    guard let journalFile = try? RecordingTrash.File(Export.journalURL(for: url)) else {
      throw Failure("Для синхронизации видео нужен исходный журнал встречи .jitsi.json.")
    }
    let journal = try readJournal(url)
    try journalFile.validate()
    guard let clips = journal.videoClips, !clips.isEmpty, clips.count <= 4096 else {
      throw Failure("В журнале нет подходящих отметок времени для видео.")
    }
    let audioFile = try RecordingTrash.File(url)
    let media = try await Media(url)
    var lanes = [Lane](), parts = [Part]()
    var ids = [String: Int]()
    for (i, entry) in clips.enumerated() {
      try Task.checkCancellation()
      let kind = entry.source
      let byPerson = kind == .screen || kind == .cameras
      let who = byPerson ? (entry.participant ?? "clip-\(i)") : ""
      let key = kind.rawValue + ":" + who
      let lane = ids[key] ?? lanes.count
      if ids[key] == nil {
        ids[key] = lane
        var name = kind == .cameras ? "Камера" : kind.title
        if byPerson {
          if let label = journal.participantTracks?[who] {
            name += " · " + MeetingLabel.display(label)
          } else {
            name += " · \(lane + 1)"
          }
          if lanes.contains(where: { $0.name == name }) { name += " (\(lane + 1))" }
        }
        lanes.append(Lane(id: lane, kind: kind, name: name))
      }
      let suffix = entry.suffix
      guard suffix.hasSuffix(".jitsi.mp4"), !suffix.contains("/"), !suffix.contains("\0"),
        (suffix as NSString).lastPathComponent == suffix, suffix.utf8.count < 256 else {
        throw Failure("В журнале некорректное имя видеофрагмента № \(i + 1).")
      }
      let file = Export.videoURL(for: url, suffix: suffix)
      let part: Part
      do {
        let stamp = try RecordingTrash.File(file)
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
          throw Failure("В файле нет видео.")
        }
        let (range, size, transform) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
        let start = entry.audioSeconds
        let end = min(media.duration, start + range.duration.seconds)
        guard start.isFinite, range.duration.seconds.isFinite, end > max(0, start),
          size.width > 0, size.height > 0 else { throw Failure("Вне шкалы записи или пустое видео.") }
        // Metadata alone can survive a truncated or damaged first keyframe.
        let probe = AVAssetImageGenerator(asset: asset)
        probe.maximumSize = CGSize(width: 64, height: 64)
        _ = try await probe.image(at: range.start)
        let interval = MovieTimeline.Interval(id: i, lane: lane, range: max(0, start)..<end)
        part = Part(id: i, url: file, interval: interval, asset: asset, track: track, size: size,
          transform: transform, stamp: stamp, issue: nil, sourceStart: range.start.seconds + max(0, -start))
      } catch {
        part = Part(id: i, url: file, interval: nil, asset: nil, track: nil, size: .zero, transform: .identity,
          stamp: nil, issue: error.localizedDescription, sourceStart: 0)
      }
      lanes[lane].parts.append(part)
      parts.append(part)
    }
    let priority: [VideoSource] = [.screen, .speaker, .tab, .cameras, .mine]
    lanes.sort { priority.firstIndex(of: $0.kind)! < priority.firstIndex(of: $1.kind)! }
    try Task.checkCancellation()
    try audioFile.validate()
    let card = try await MovieCard.make()
    return MovieProject(media: media, audioFile: audioFile, journalFile: journalFile,
      lanes: lanes, parts: parts, card: card)
  }
}
