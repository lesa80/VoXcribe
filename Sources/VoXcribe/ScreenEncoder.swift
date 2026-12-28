import AVFoundation
import ScreenCaptureKit

struct ScreenQuality: Equatable {
  var height = 1080
  var fps = 30
  var hevc = false
  var cursor = true
  var clicks = false

  func dimensions(_ pixels: CGSize) -> CGSize {
    let limit = height == 0 ? 4320 : height
    let landscape = pixels.width >= pixels.height
    let short = min(pixels.width, pixels.height)
    let long = max(pixels.width, pixels.height)
    let scale = min(1, CGFloat(limit) / max(1, short), CGFloat(limit) * 16 / 9 / max(1, long))
    func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded(.down) * 2) }
    let size = CGSize(width: even(long), height: even(short))
    return landscape ? size : CGSize(width: size.height, height: size.width)
  }
}

// A separate serial queue per take. Never wait for the encoder on the audio queue.
final class ScreenEncoder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  let queue = DispatchQueue(label: "vox.screen.frames", qos: .userInitiated)
  let size: CGSize
  let url: URL
  private let quality: ScreenQuality
  private let zero: Double
  private let name: String
  private let lane: String
  private let writer: AVAssetWriter
  private let input: SampleSink
  private var first: Double?
  private var last: CMSampleBuffer?
  private var lastTime = CMTime.invalid
  private var ended = false
  private var issue: Error?
  var interrupted: ((ScreenEncoder, String) -> Void)?

  init(url: URL, name: String, lane: String, zero: Double, size: CGSize, quality: ScreenQuality) throws {
    self.url = url
    self.name = name
    self.lane = lane
    self.zero = zero
    self.size = size
    self.quality = quality
    writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: quality.hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
      AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoExpectedSourceFrameRateKey: quality.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2,
        AVVideoAllowFrameReorderingKey: false
      ]
    ]
    guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
      throw Failure("Выберите меньшее разрешение или другой кодек.")
    }
    let track = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    if #unavailable(macOS 26) { track.expectsMediaDataInRealTime = true }
    guard writer.canAdd(track) else { throw Failure("Не удалось создать видеодорожку.") }
    input = SampleSink(writer, track)
    super.init()
    try SampleSink.start(writer)
  }

  func checkStartup() {
    queue.asyncAfter(deadline: .now() + 6) { [weak self] in
      guard let self, !self.ended, self.first == nil, self.issue == nil else { return }
      self.interrupted?(self, "Источник не передаёт изображение. Выберите другой дисплей или окно.")
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    interrupted?(self, "Источник экрана недоступен. Выберите другой дисплей или окно.")
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid, !ended, issue == nil,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]], let fields = attachments.first,
      let status = fields[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
    let stamp = (fields[.displayTime] as? UInt64).map { AVAudioTime.seconds(forHostTime: $0) }
      ?? sampleBuffer.presentationTimeStamp.seconds
    do { try append(sampleBuffer, at: max(0, stamp - zero)) }
    catch {
      issue = error
      interrupted?(self, "Запись экрана прервана. " + error.localizedDescription)
    }
  }

  func append(_ frame: CMSampleBuffer, at seconds: Double) throws {
    guard seconds.isFinite, let image = frame.imageBuffer, let format = frame.formatDescription else { return }
    let pts = CMTime(seconds: seconds - (first ?? seconds), preferredTimescale: 60000)
    guard !lastTime.isValid || pts > lastTime else { return }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(quality.fps)),
      presentationTimeStamp: pts, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
      formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else {
      throw Failure("Не удалось подготовить кадр.")
    }
    guard try input.append(sample) else { return }
    if first == nil { first = seconds }
    lastTime = pts
    last = frame
  }

  func finish(at seconds: Double) async throws -> VideoClip {
    let start: Double = try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        ended = true
        do {
          if let issue { throw issue }
          guard let first, let last, seconds > first else { throw Failure("Источник не передал видеокадры.") }
          // ScreenCaptureKit may deliver just one frame for a static desktop.
          try append(last, at: seconds - 1 / Double(quality.fps))
          writer.endSession(atSourceTime: CMTime(seconds: seconds - first, preferredTimescale: 60000))
          input.finish()
          self.last = nil
          continuation.resume(returning: first)
        } catch {
          writer.cancelWriting()
          continuation.resume(throwing: error)
        }
      }
    }
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure("Не удалось сохранить видео.") }
    return VideoClip(suffix: url.lastPathComponent, source: .screen, participant: lane,
      audioSeconds: start, width: Int(size.width), height: Int(size.height), localName: name)
  }
}
