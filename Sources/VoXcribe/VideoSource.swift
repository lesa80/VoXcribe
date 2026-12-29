import AVFoundation
import Foundation

enum VideoSource: String, CaseIterable, Codable {
  case tab, screen, speaker, cameras, mine
  var title: String {
    switch self {
    case .tab: "Вся вкладка конференции"
    case .screen: "Демонстрация экрана"
    case .speaker: "Активный выступающий"
    case .cameras: "Камеры участников"
    case .mine: "Моя камера"
    }
  }
}

struct VideoClip: Codable {
  // Repeated fragments of a single participant belong to one source.
  func laneParticipant(index: Int) -> String? {
    guard source == .screen || source == .cameras else { return nil }
    return participant ?? "clip-\(index)"
  }

  // A merged video lane may span different participant IDs, or split a
  // singleton source (tab, speaker, own camera) into separate recordings.
  var mergedLane: Int? = nil
  var mergedTitle: String? = nil
  var voiceOccurrence: Int? = nil
  func laneKey(index: Int) -> String {
    let id = mergedLane.map { "merged-\($0)" } ?? (laneParticipant(index: index) ?? "")
    return source.rawValue + ":" + id
  }

  let suffix: String
  let source: VideoSource
  let participant: String?
  let audioSeconds: Double
  let width: Int
  let height: Int
  var localName: String? = nil
  // A merged segment may start inside the file or end before its last frame.
  var sourceOffset: Double? = nil
  var duration: Double? = nil

  func file(for audio: URL) throws -> URL {
    guard suffix.hasSuffix(localName == nil ? ".jitsi.mp4" : ".screen.mp4"),
      !suffix.contains("/"), !suffix.contains("\0"),
      (suffix as NSString).lastPathComponent == suffix, suffix.utf8.count < 256 else {
      throw Failure("В журнале некорректное имя видеофрагмента.")
    }
    return Export.videoURL(for: audio, suffix: suffix)
  }

  struct Segment {
    let stamp: RecordingTrash.File
    let asset: AVURLAsset
    let track: AVAssetTrack
    let size: CGSize
    let transform: CGAffineTransform
    let range: Range<Double>
    let offset: Double
    let sourceStart: Double
  }

  func open(_ file: URL, duration timeline: Double) async throws -> Segment {
    let stamp = try RecordingTrash.File(file)
    let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw Failure("В файле нет видео.")
    }
    let (bounds, size, transform) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
    let offset = sourceOffset ?? 0
    let length = bounds.duration.seconds
    let end = min(timeline, audioSeconds + min(duration ?? length, length - offset))
    let start = max(0, audioSeconds)
    guard audioSeconds.isFinite, length.isFinite, offset >= 0, end > start,
      size.width > 0, size.height > 0 else { throw Failure("Вне шкалы записи или пустое видео.") }
    // Metadata alone can survive a truncated or damaged first keyframe.
    let probe = AVAssetImageGenerator(asset: asset)
    probe.maximumSize = CGSize(width: 64, height: 64)
    _ = try await probe.image(at: bounds.start)
    let trim = offset + max(0, -audioSeconds)
    return Segment(stamp: stamp, asset: asset, track: track, size: size, transform: transform,
      range: start..<end, offset: trim, sourceStart: bounds.start.seconds + trim)
  }
}

struct VideoJournal: Codable {
  static let limit = 4096
  let videoClips: [VideoClip]?
  let participantTracks: [String: String]?

  static func read(_ audio: URL) throws -> (journal: VideoJournal, data: Data) {
    let url = Export.videoJournal(for: audio)
    guard let file = try? RecordingTrash.File(url), file.size <= 64 * 1024 * 1024,
      let data = try? Data(contentsOf: url), let journal = try? JSONDecoder().decode(VideoJournal.self, from: data) else {
      throw Failure("Журнал видео отсутствует или повреждён.")
    }
    return (journal, data)
  }
}
