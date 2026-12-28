import AVFoundation
import Foundation

/// One journal per local recording. Only relative, numbered files owned by this recording.
struct ScreenMovie: Codable {
  var videoClips: [VideoClip] = []

  static func movieURL(_ audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension("screen.mp4")
  }

  // Keep original video segments for editing and mux the mixed AAC track without another encode.
  static func publish(_ audio: URL) async throws -> URL {
    let project = try await MovieProject.load(audio)
    guard let sound = project.media.tracks.first(where: { $0.label == "Микс" }) ?? project.media.tracks.first,
          !project.parts.isEmpty, project.parts.allSatisfy({ $0.interval != nil && $0.track != nil }) else {
      throw Failure("Не все фрагменты записи экрана доступны.")
    }
    let output = movieURL(audio)
    let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: temporary) }
    let composition = AVMutableComposition()
    guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let mix = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw Failure("Не удалось создать дорожки MP4.") }
    let source = try await sound.audio.load(.timeRange)
    try mix.insertTimeRange(source, of: sound.audio, at: .zero)
    func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60000) }
    var cursor = CMTime.zero
    for part in project.parts {
      guard let range = part.interval?.range, let track = part.track else { continue }
      let start = max(time(range.lowerBound), cursor)
      let end = min(time(range.upperBound), source.duration)
      guard end > start else { continue }
      if start > cursor {
        video.insertEmptyTimeRange(CMTimeRange(start: cursor, end: start))
      }
      let bounds = try await track.load(.timeRange)
      let duration = min(bounds.duration, end - start)
      try video.insertTimeRange(CMTimeRange(start: bounds.start, duration: duration), of: track, at: start)
      cursor = start + duration
    }
    guard cursor > .zero, let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
    else { throw Failure("Не удалось собрать видео со звуком.") }
    if #available(macOS 15, *) {
      try await export.export(to: temporary, as: .mp4)
    } else {
      export.outputURL = temporary
      export.outputFileType = .mp4
      await export.export()
      guard export.status == .completed else { throw export.error ?? Failure("Ошибка экспорта MP4.") }
    }
    let check = AVURLAsset(url: temporary)
    guard try await check.loadTracks(withMediaType: .audio).count == 1,
          try await check.loadTracks(withMediaType: .video).count == 1,
          abs(try await check.load(.duration).seconds - source.duration.seconds) < 0.25 else {
      throw Failure("Не удалось проверить дорожки MP4.")
    }
    try FileManager.default.moveItem(at: temporary, to: output)
    return output
  }
}
