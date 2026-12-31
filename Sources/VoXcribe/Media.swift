import AVFoundation
import Foundation

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

func clockText(_ seconds: Double) -> String {
  let n = seconds.isFinite ? max(0, Int(seconds)) : 0
  return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
}

enum MeetingLabel {
  static let prefix = "Jitsi · "
  static let telemost = "Телемост · "
  static let telemostMix = "Микс Телемоста"
  static func isParticipant(_ name: String) -> Bool {
    name.hasPrefix(prefix) || name.hasPrefix(telemost)
  }
  static func isLocal(_ name: String) -> Bool {
    name == prefix + localName || name == telemost + localName
  }
  static func isMix(_ name: String?) -> Bool {
    name == "Микс" || name == mix || name == telemostMix
  }
  static let localName = "Вы"
  static let mix = "Микс Jitsi"
  static let backup = "Системный звук · резерв"
  static func display(_ raw: String) -> String {
    if raw.hasPrefix(telemost) { return String(raw.dropFirst(telemost.count)) }
    return raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
  }
}

struct Track: Identifiable {
  let id: Int
  let label: String
  let audio: AVAssetTrack

  enum ChatRole { case microphone, localParticipant, other }

  // The meeting recorder reserves this track title for the local participant.
  // Older merged projects may also prefix the ordinary microphone.
  var chatRole: ChatRole {
    if MeetingLabel.isLocal(label) { return .localParticipant }
    if MeetingLabel.display(label) == "Микрофон" { return .microphone }
    return .other
  }
}
struct Media {
  let url: URL
  let duration: Double
  let asset: AVURLAsset
  let tracks: [Track]
  let fileNumber: UInt64?
  static let mixMarker = "VoXcribe playback mix"
  private let mixIndex: Int?

  func chatRole(for track: Int?) -> Track.ChatRole {
    guard let track, tracks.indices.contains(track) else { return .other }
    return tracks[track].chatRole
  }

  func label(for track: Track) -> String {
    let name = MeetingLabel.display(track.label).components(separatedBy: .newlines).joined(
      separator: " ")
    return tracks.filter { $0.label == track.label }.count > 1
      ? "Дорожка \(track.id+1) · \(name)" : name
  }
  var isMeeting: Bool {
    tracks.contains { MeetingLabel.isParticipant($0.label) || $0.label == MeetingLabel.backup }
  }
  // VoXcribe writes the derived playback mix first. Never mix it back into its sources.
  var sourceTracks: [Track] {
    guard let mixIndex else { return tracks }
    return tracks.filter { $0.id != mixIndex }
  }
  var defaultIDs: Set<Int> {
    let sources = sourceTracks
    if isMeeting || sources.count < tracks.count {
      return Set(sources.filter { $0.label != MeetingLabel.backup }.map(\.id))
    }
    return Set(tracks.prefix(1).map(\.id))
  }
  init(_ file: URL) async throws {
    let source = AVURLAsset(url: file)
    let audio = try await source.loadTracks(withMediaType: .audio)
    guard !audio.isEmpty else { throw Failure("В файле нет доступного звука.") }
    var list = [Track]()
    var mix: Int?
    for (i, t) in audio.enumerated() {
      let metadata = (try? await t.load(.commonMetadata)) ?? []
      let title = metadata.first(where: { $0.commonKey == .commonKeyTitle })
      let name = try? await title?.load(.stringValue)
      if i == 0, audio.count > 1, MeetingLabel.isMix(name),
        let description = metadata.first(where: { $0.commonKey == .commonKeyDescription }),
        (try? await description.load(.stringValue)) == Self.mixMarker {
        mix = i
      }
      let lang = try? await t.load(.languageCode)
      let suffix = (lang != nil && lang != "und") ? " · " + (lang ?? "") : ""
      list.append(Track(id: i, label: name ?? "Дорожка \(i+1)" + suffix, audio: t))
    }
    let d = try await source.load(.duration).seconds
    guard d.isFinite, d > 0 else { throw Failure("Не удалось определить длину записи.") }
    url = file
    duration = d
    asset = source
    tracks = list
    // Older recordings have no explicit marker. Only infer a mix in known layouts.
    if mix == nil, list.count == 3, Set(list.map(\.label)) == ["Микс", "Микрофон", "Система"] {
      mix = list.first { $0.label == "Микс" }?.id
    } else if mix == nil, list.contains(where: { MeetingLabel.isParticipant($0.label) }) {
      mix = list.first { $0.label == MeetingLabel.mix || $0.label == MeetingLabel.telemostMix }?.id
    }
    mixIndex = mix
    fileNumber = (try? FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)?.uint64Value
  }
}

// Decode only the requested audio track. Keep at most one model window plus one media packet.
final class PCMReader {
  let reader: AVAssetReader
  private let decode: () async throws -> (Double, [Float])?
  var samples = [Float]()
  var start: Double?
  private(set) var packetTime = 0.0
  var eof = false
  init(_ media: Media, _ track: Track, sampleRate: Double = 16000, fromFrame: Int = 0) throws {
    reader = try AVAssetReader(asset: media.asset)
    let output = AVAssetReaderTrackOutput(
      track: track.audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsNonInterleaved: false,
      ])
    guard reader.canAdd(output) else { throw Failure("Неподдерживаемая дорожка.") }
    if fromFrame > 0 {
      reader.timeRange = CMTimeRange(start: CMTime(value: Int64(fromFrame), timescale: Int32(sampleRate)), duration: .positiveInfinity)
    }
    if #available(macOS 26, *) {
      let provider = reader.outputProvider(for: output)
      decode = {
        guard let packet = try await provider.next() else { return nil }
        return try packet.withUnsafeSampleBuffer { try PCMReader.unpack($0) }
      }
      try reader.start()
    } else {
      reader.add(output)
      decode = {
        guard let sample = output.copyNextSampleBuffer() else { return nil }
        return try PCMReader.unpack(sample)
      }
      guard reader.startReading() else { throw reader.error ?? Failure("Аудиокодек недоступен.") }
    }
  }
  func packet() async throws -> [Float]? {
    guard let (time, block) = try await decode() else {
      if let e = reader.error { throw e }
      eof = true
      return nil
    }
    packetTime = time
    if start == nil { start = max(0, time) }
    return block
  }
  private static func unpack(_ sample: CMSampleBuffer) throws -> (Double, [Float]) {
    try autoreleasepool {
      let packetTime = sample.presentationTimeStamp.seconds
      guard packetTime.isFinite else { throw Failure("Не удалось прочитать время аудиопакета.") }
      guard let bytes = sample.dataBuffer else {
        throw Failure("Не удалось прочитать данные PCM.")
      }
      let n = CMBlockBufferGetDataLength(bytes)
      var block = [Float](repeating: 0, count: n / 4)
      guard n > 0, n % 4 == 0,
        block.withUnsafeMutableBytes({
          CMBlockBufferCopyDataBytes(
            bytes, atOffset: 0, dataLength: n, destination: $0.baseAddress!)
        }) == noErr
      else { throw Failure("Ошибка декодирования.") }
      guard block.allSatisfy({ $0.isFinite && abs($0) < 1000 }) else {
        throw Failure("Некорректные значения звуковых отсчётов.")
      }
      return (packetTime, block)
    }
  }
  func next() async throws -> (Double, [Float])? {
    while !eof && samples.count < 480000 {
      guard let block = try await packet() else { break }
      samples.append(contentsOf: block)
    }
    guard samples.count >= 320 else { return nil }
    var count = samples.count
    if count >= 480000 {
      // Search for the quietest 160 ms near the end of each window.
      var lowest = Double.infinity
      for i in stride(from: 20 * 16000, to: 478000, by: 640) {
        var energy = 0.0
        for j in (i - 1280)..<(i + 1280) { energy += Double(samples[j] * samples[j]) }
        let score = (energy + 0.00001) * (1.0 - Double(i - 320000) / 400000)
        if score < lowest {
          lowest = score
          count = i
        }
      }
    }
    let t = start ?? 0
    let block = Array(samples.prefix(count))
    start = t + Double(count) / 16000
    samples.removeFirst(count)
    return (t, block)
  }
}

/// Maps compressed ASR time back to the file. At a cut, the start belongs to the
/// next interval and the end to the previous one.
struct SpeechWindow {
  private(set) var samples = [Float]()
  private var offsets = [(first: Int, origin: Double)]()
  mutating func append(_ input: [Float], range: Range<Int>, origin: Double) {
    guard !range.isEmpty else { return }
    offsets.append((samples.count, origin + Double(range.lowerBound)/16000))
    samples.append(contentsOf: input[range])
  }
  func time(_ seconds: Double, end: Bool = false) -> Double {
    let frame = min(Double(samples.count), max(0, seconds*16000))
    let span = offsets.last { end ? Double($0.first) < frame : Double($0.first) <= frame } ?? offsets.first
    guard let span else { return 0 }
    return span.origin + (frame - Double(span.first))/16000
  }
}
