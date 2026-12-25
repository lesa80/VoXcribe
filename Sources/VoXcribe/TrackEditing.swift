import Accelerate
import Foundation

/// Both sources use the same edit list. Cutting closes a gap on both, muting preserves time.
struct EditTimeline: Equatable {
  struct Span: Equatable {
    var source: Range<Int>
    var muted: Set<Int> = []
  }
  private(set) var spans: [Span]
  var count: Int { spans.reduce(0) { $0 + $1.source.count } }

  init(frames: Int) { spans = [Span(source: 0..<frames)] }

  // A cut maps to the start of the next surviving span.
  func editedFrame(forSource frame: Int) -> Int {
    var offset = 0
    for span in spans {
      if frame < span.source.upperBound { return offset + max(0, frame - span.source.lowerBound) }
      offset += span.source.count
    }
    return offset
  }

  func sourceFrame(forEdited frame: Int) -> Int {
    var remaining = max(0, frame)
    for span in spans {
      if remaining < span.source.count { return span.source.lowerBound + remaining }
      remaining -= span.source.count
    }
    return spans.last?.source.upperBound ?? 0
  }

  func slice(_ range: Range<Int>) -> [Span] {
    var cursor = 0
    return spans.compactMap { span in
      let base = cursor
      cursor += span.source.count
      let part = range.clamped(to: base..<cursor)
      guard !part.isEmpty else { return nil }
      let start = span.source.lowerBound + part.lowerBound - base
      return Span(source: start..<(start + part.count), muted: span.muted)
    }
  }

  mutating func edit(_ range: Range<Int>, mute track: Int? = nil) {
    guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= count,
      track != nil || range.count < count
    else { return }
    let middle: [Span] =
      track.map { id in
        slice(range).map { part in
          var copy = part
          copy.muted.insert(id)
          return copy
        }
      } ?? []
    spans = slice(0..<range.lowerBound) + middle + slice(range.upperBound..<count)
  }
}

struct SplitPlan: Identifiable {
  let id = UUID()
  let timeline: EditTimeline
  let cursor: Int
  let parts: [Part]
  struct Part {
    let range: Range<Int>
    let url: URL
  }

  init(audio: EditAudio, timeline: EditTimeline, cursor: Int) {
    self.timeline = timeline
    self.cursor = cursor
    parts = [0..<cursor, cursor..<timeline.count].enumerated().map { i, range in
      var index = 1
      let url = Export.availableURL(audio.outputURL("часть \(i+1)"), from: &index)
      return Part(range: range, url: url)
    }
  }
}

struct EditAudio {
  static let rate = 48000
  static let strideSize = 480
  struct Channel: Identifiable {
    let id: Int
    let title: String
    let track: Track
    let peaks: [Float]
  }
  let url: URL
  let frames: Int
  let channels: [Channel]
  let meetingMix: Bool?
  let media: Media

  // Each consumer owns its cursors. Keep only the current packet, even for long meetings.
  final class Cursor {
    private var reader: PCMReader?
    private var packet = [Float]()
    private var first = 0
    private var next = -1
    func read(_ media: Media, track: Track, range: Range<Int>) async throws -> [Float] {
      if next != range.lowerBound {
        reader = try PCMReader(media, track, sampleRate: Double(rate), fromFrame: range.lowerBound)
        packet = []
      }
      guard let reader else { throw Failure("Не удалось открыть дорожку.") }
      var values = [Float](repeating: 0, count: range.count)
      while true {
        if packet.isEmpty {
          guard !reader.eof, let block = try await reader.packet() else { break }
          packet = block
          first = Int((reader.packetTime * Double(rate)).rounded())
        }
        if first >= range.upperBound { break }
        let end = first + packet.count
        let part = range.clamped(to: first..<end)
        if !part.isEmpty {
          let dst = part.lowerBound - range.lowerBound
          let src = part.lowerBound - first
          values.replaceSubrange(dst..<(dst + part.count), with: packet[src..<(src + part.count)])
        }
        if end > range.upperBound { break }
        packet = []
      }
      next = range.upperBound
      return values
    }
  }

  static func load(_ url: URL) async throws -> EditAudio {
    let media = try await Media(url)
    var tracks = media.tracks
    if tracks.count == 3 && Set(tracks.map(\.label)) == Set(Export.labels + ["Микс"]) {
      tracks.removeAll { $0.label == "Микс" }
    }
    let meetingMix = media.isMeeting ? tracks.contains { $0.label == MeetingLabel.mix } : nil
    if media.isMeeting { tracks.removeAll { $0.label == MeetingLabel.mix } }
    if tracks.map(\.label) == Array(Export.labels.reversed()) { tracks.reverse() }
    var channels = [Channel]()
    let frames = Int((media.duration * Double(rate)).rounded())
    guard frames > 0 else { throw Failure("Запись слишком короткая.") }
    for (i, track) in tracks.enumerated() {
      let id = tracks.count == 1 && track.label == "Система" ? 1 : i
      let decoder = Cursor()
      var peaks = [Float]()
      peaks.reserveCapacity(frames / strideSize + 1)
      for start in stride(from: 0, to: frames, by: rate * 2) {
        try Task.checkCancellation()
        let pcm = try await decoder.read(
          media, track: track, range: start..<min(frames, start + rate * 2))
        pcm.withUnsafeBufferPointer { values in
          for pos in stride(from: 0, to: values.count, by: strideSize) {
            var level: Float = 0
            vDSP_rmsqv(
              values.baseAddress! + pos, 1, &level, vDSP_Length(min(strideSize, values.count - pos))
            )
            peaks.append(level)
          }
        }
      }
      channels.append(Channel(id: id, title: track.label, track: track, peaks: peaks))
    }
    guard !channels.isEmpty else { throw Failure("Нет доступных дорожек.") }
    return EditAudio(
      url: url, frames: frames, channels: channels, meetingMix: meetingMix, media: media)
  }

  func amplitudes(_ channel: Channel, timeline: EditTimeline) -> [Float] {
    var out = [Float]()
    for span in timeline.spans {
      let levels = channel.peaks
      for i in stride(from: span.source.lowerBound, to: span.source.upperBound, by: Self.strideSize)
      {
        let index = i / Self.strideSize
        out.append(span.muted.contains(channel.id) || index >= levels.count ? 0 : levels[index])
      }
    }
    return out
  }

  func samples(
    _ channel: Channel, timeline: EditTimeline, range: Range<Int>, cursor: Cursor = Cursor()
  ) async throws -> [Float] {
    var result = [Float]()
    for span in timeline.slice(range) {
      if span.muted.contains(channel.id) {
        result.append(contentsOf: repeatElement(0, count: span.source.count))
      } else {
        result.append(contentsOf: try await cursor.read(media, track: channel.track, range: span.source))
      }
    }
    return result
  }

  func outputURL(_ suffix: String) -> URL {
    let name = url.deletingPathExtension().lastPathComponent + " — " + suffix + ".m4a"
    return url.deletingLastPathComponent().appendingPathComponent(name)
  }

  func save(
    _ timeline: EditTimeline, range: Range<Int>, plannedURL: URL? = nil, omitted: Set<Int> = [],
    includeMix: Bool? = nil
  ) async throws -> URL {
    let included = channels.filter { !omitted.contains($0.id) }
    guard !included.isEmpty else { throw Failure("Выберите хотя бы одну дорожку.") }
    let cursors = included.map { _ in Cursor() }
    let destination = plannedURL.map(Export.Destination.chosen) ?? .derived(outputURL("монтаж"))
    if let plannedURL,
      FileManager.default.fileExists(
        atPath: plannedURL.deletingPathExtension().appendingPathExtension("txt").path)
    {
      throw Failure("Имя уже занято расшифровкой. Повторите разделение.")
    }
    let meeting = meetingMix != nil
    let mix =
      meeting
      ? (includeMix ?? meetingMix ?? false) && included.contains { $0.title != MeetingLabel.backup }
      : included.count == 2
    return try await Export(folder: url.deletingLastPathComponent(), destination: destination)
      .encode(
        labels: included.map(\.title), frames: range.count, meeting: meeting, makeMix: mix
      ) { block in
        let part = (range.lowerBound + block.lowerBound)..<(range.lowerBound + block.upperBound)
        var blocks = [[Float]]()
        for i in included.indices {
          blocks.append(try await samples(included[i], timeline: timeline, range: part, cursor: cursors[i]))
        }
        return blocks
      }
  }
}
