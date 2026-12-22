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

struct VideoOptions: Codable {
  var sources: Set<VideoSource> = []
  var quality = 0
  var fps = 15

  static func restored() -> Self {
    guard let data = UserDefaults.standard.data(forKey: "jitsiVideo"),
      let value = try? JSONDecoder().decode(Self.self, from: data),
      [0, 720, 1080].contains(value.quality), [5, 15, 30].contains(value.fps)
    else { return Self() }
    return value
  }
  var message: [String: Any] {
    ["sources": sources.map(\.rawValue), "quality": quality, "fps": fps]
  }
}

struct VideoClip: Codable {
  let suffix: String
  let source: VideoSource
  let participant: String?
  let audioSeconds: Double
  let width: Int
  let height: Int
}

// A session owns the writers until their asynchronous MP4 finalization has completed.
// Chrome sends length-prefixed AVC samples. No decoding or re-encoding on the audio path.
final class MeetingVideo {
  private let lock = NSLock()
  private let pending = DispatchGroup()
  private let folder: URL
  private let site: String
  private let room: String
  let options: VideoOptions
  private var token = ""
  private var names = [String: String]()
  private var streams = [UUID: VideoWriter]()
  private var partial = [UUID: Parts]()
  private var clips = [VideoClip]()
  private var issue = false
  private var started = 0.0
  private var offset = 0.0

  private struct Parts {
    var seq: Int
    var next = 0
    var bytes = Data()
    var avcc: String?
  }

  init(folder: URL, site: String, room: String, options: VideoOptions) {
    self.folder = folder
    self.site = site
    self.room = room
    self.options = options
  }
  func route(_ token: String, names: [String: String], seconds: Double) {
    lock.withLock {
      self.names = names
      if token != self.token {
        closeAll()
        self.token = token
        started = Date().timeIntervalSince1970
        offset = seconds
      }
    }
  }
  private func closeAll() {
    partial.removeAll()
    for writer in streams.values { finish(writer) }
    streams.removeAll()
  }
  private func finish(_ writer: VideoWriter) {
    pending.enter()
    writer.finish { [self] ok in
      if !ok { lock.withLock { issue = true } }
      pending.leave()
    }
  }
  func suspend() {
    lock.withLock { token = ""; closeAll() }
  }
  func snapshot() -> (clips: [VideoClip], count: Int, failed: Bool, tabStream: String?, tabSize: String?) {
    lock.withLock {
      // Confirm only after the first sample has been appended to the MP4 writer.
      let tab = streams.first { $0.value.clip.source == .tab && $0.value.last >= 0 }
      let size = tab.map { "\($0.value.clip.width) × \($0.value.clip.height)" }
      return (clips, streams.count, issue, tab?.key.uuidString.lowercased(), size)
    }
  }
  func waitForFiles() async -> Bool {
    await withCheckedContinuation { continuation in
      pending.notify(queue: .global()) { [self] in continuation.resume(returning: !snapshot().failed) }
    }
  }

  func consume(_ event: BrowserEvent) {
    lock.lock()
    defer { lock.unlock() }
    guard !token.isEmpty, event.token == token, event.site == site, event.meeting == room,
      let kind = event.kind.flatMap(VideoSource.init), options.sources.contains(kind),
      let id = event.id, let stream = event.stream.flatMap(UUID.init(uuidString:))
    else { return }
    if event.done == true {
      partial[stream] = nil
      if let writer = streams.removeValue(forKey: stream) { finish(writer) }
      return
    }
    switch kind {
    case .tab: guard id == "tab" else { return }
    case .speaker: guard id == "speaker" else { return }
    case .cameras: guard id != "self", names[id] != nil else { return }
    case .mine: guard id == "self" else { return }
    case .screen: guard names[id] != nil else { return }
    }
    guard let seq = event.seq, (0..<Int.max).contains(seq), let part = event.part, (0..<64).contains(part),
      let data = event.bytes.flatMap({ Data(base64Encoded: $0) }), (1...65536).contains(data.count),
      let time = event.time.map({ $0 / 1000 }), time >= started - 0.1,
      (-0.2...4).contains(Date().timeIntervalSince1970 - time),
      let width = event.width, let height = event.height,
      (2...8192).contains(width), (2...8192).contains(height), width * height <= 36_000_000,
      options.quality == 0 || (min(width, height) <= options.quality && max(width, height) <= options.quality * 16 / 9)
    else { return }
    if part == 0 {
      guard partial.count < 32 || partial[stream] != nil else { issue = true; return }
      partial[stream] = Parts(seq: seq)
    }
    guard partial[stream]?.seq == seq, partial[stream]?.next == part else { issue = true; return }
    partial[stream]?.bytes.append(data)
    partial[stream]?.next += 1
    // Configuration is sent on the first fragment of each key frame.
    if part == 0 { partial[stream]?.avcc = event.avcc }
    guard event.last == true, let sample = partial.removeValue(forKey: stream) else { return }
    let key = event.key == true
    do {
      if streams[stream] == nil {
        guard key, let avcc = sample.avcc.flatMap({ Data(base64Encoded: $0) }),
          (7...3072).contains(avcc.count), avcc.first == 1, streams.count < 32, clips.count < 4096
        else { issue = true; return }
        let participant = kind == .cameras || kind == .screen ? id : nil
        let name = participant.flatMap { names[$0] }.map { Conference.safeTitle($0) } ?? ""
        var title = kind == .cameras ? "Камера" : kind.title
        if !name.isEmpty { title += " " + name }
        while title.utf8.count > 70 { title.removeLast() }
        let suffix = String(format: "%03d ", clips.count + 1) + title + ".jitsi.mp4"
        let clip = VideoClip(suffix: suffix, source: kind, participant: participant,
          audioSeconds: offset + max(0, time - started), width: width, height: height)
        streams[stream] = try VideoWriter(folder: folder, clip: clip, avcc: avcc,
          fps: options.fps, start: time)
        clips.append(clip)
      }
      guard let writer = streams[stream] else { return }
      if try !writer.append(sample.bytes, time: time, seq: seq, key: key) { issue = true }
    } catch {
      issue = true
      if let writer = streams.removeValue(forKey: stream) { finish(writer) }
    }
  }
}

private final class VideoWriter {
  let writer: AVAssetWriter
  let sink: SampleSink
  let format: CMVideoFormatDescription
  let start: Double
  let fps: Int
  let target: URL
  var next: Int?
  let clip: VideoClip
  var last = -1.0

  init(folder: URL, clip: VideoClip, avcc: Data, fps: Int, start: Double) throws {
    self.start = start
    self.fps = fps
    self.clip = clip
    target = folder.appendingPathComponent(clip.suffix)
    let tmp = folder.appendingPathComponent(UUID().uuidString + ".partial.mp4")
    let ext = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["avcC": avcc]] as CFDictionary
    var description: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264,
      width: Int32(clip.width), height: Int32(clip.height), extensions: ext, formatDescriptionOut: &description) == 0,
      let description else { throw Failure("Не удалось прочитать формат видео.") }
    format = description
    writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw Failure("Не удалось добавить видео.") }
    sink = SampleSink(writer, input)
    try SampleSink.start(writer)
  }

  func append(_ data: Data, time: Double, seq: Int, key: Bool) throws -> Bool {
    if writer.status != .writing { throw writer.error ?? Failure("Запись MP4 прервана.") }
    guard time - start > last, (key || seq == next) else {
      next = nil
      return false
    }
    var block: CMBlockBuffer?
    let error = Failure("Не удалось записать кадр.")
    var size = data.count
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
      blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
      blockBufferOut: &block) == 0, let block else { throw error }
    let result = data.withUnsafeBytes {
      CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
    }
    let pts = CMTime(seconds: time-start, preferredTimescale: 60000)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(fps)),
      presentationTimeStamp: pts, decodeTimeStamp: pts)
    var sample: CMSampleBuffer?
    guard result == 0, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block,
      formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
      sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == 0,
      let sample else { throw error }
    if !key, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    guard try sink.append(sample) else {
      next = nil
      return false
    }
    last = time-start
    next = seq+1
    return true
  }

  func finish(_ complete: @escaping (Bool) -> Void) {
    guard writer.status == .writing, last >= 0 else {
      if writer.status == .writing { writer.cancelWriting() }
      DispatchQueue.global().async { complete(false) }
      return
    }
    // Chrome may emit only one frame for a stationary slide.
    let end = max(last + 1.0 / Double(fps), Date().timeIntervalSince1970 - start)
    writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 60000))
    sink.finish()
    writer.finishWriting { [self] in
      do {
        guard writer.status == .completed else { throw Failure("Не удалось сохранить MP4.") }
        try FileManager.default.moveItem(at: writer.outputURL, to: target)
        complete(true)
      } catch { complete(false) }
    }
  }
}
