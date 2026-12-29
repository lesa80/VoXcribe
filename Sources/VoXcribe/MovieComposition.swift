import AVFoundation
import CoreText
import Foundation

// A single still frame can be stretched over any gap by AVFoundation. Both the
// player and the file renderer see exactly the same card, even at the start.
final class MovieCard {
  let url: URL
  let asset: AVURLAsset
  let track: AVAssetTrack
  let range: CMTimeRange
  private init(_ asset: AVURLAsset, _ track: AVAssetTrack, _ range: CMTimeRange) {
    self.asset = asset
    self.url = asset.url
    self.track = track
    self.range = range
  }
  deinit { try? FileManager.default.removeItem(at: url) }

  static func make() async throws -> MovieCard {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    do {
      let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720])
      let sink = SampleSink(writer, input)
      try SampleSink.start(writer)
      let sample = try still()
      while try !sink.append(sample) {
        guard writer.status == .writing else { throw writer.error ?? Failure("Не удалось создать заставку.") }
        try await Task.sleep(nanoseconds: 2_000_000)
      }
      sink.finish()
      await writer.finishWriting()
      guard writer.status == .completed else { throw writer.error ?? Failure("Ошибка заставки.") }
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("Не удалось прочитать заставку.")
      }
      return try await MovieCard(asset, track, track.load(.timeRange))
    } catch {
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }

  static func still(width: Int = 1280, height: Int = 720, color: CGColor = CGColor(red: 0.08,
    green: 0.11, blue: 0.17, alpha: 1), text: String = "Только звук") throws -> CMSampleBuffer {
    var pixel: CVPixelBuffer?
    let failure = Failure("Не удалось подготовить видеокадр.")
    guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel) == 0,
      let pixel else { throw failure }
    CVPixelBufferLockBaseAddress(pixel, [])
    defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width,
      height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { throw failure }
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let label = NSAttributedString(string: text, attributes: [
      .init(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 38, nil),
      .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.92, alpha: 1)])
    let line = CTLineCreateWithAttributedString(label)
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textPosition = CGPoint(x: CGFloat(width)/2 - bounds.midX, y: CGFloat(height)/2 - bounds.midY)
    CTLineDraw(line, context)
    var desc: CMVideoFormatDescription?, sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1),
      presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel,
      formatDescriptionOut: &desc) == 0, let desc,
      CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel,
        formatDescription: desc, sampleTiming: &timing, sampleBufferOut: &sample) == 0,
      let sample else { throw failure }
    return sample
  }
}

struct MovieComposition {
  let asset: AVMutableComposition
  let video: AVVideoComposition
  let original: AVAsset
  var presentation = MoviePresentation()
  let audio: AVAudioMix
  var inputs: [RecordingTrash.File]
  let fps: Int
  let endTime: CMTime
  var duration: Double { endTime.seconds }
  // Keeps the temporary card alive while a reader or player uses the composition.
  let card: MovieCard

  static func frame(_ layout: MovieLayout, index: Int, count: Int, canvas: CGSize) -> CGRect {
    let full = CGRect(origin: .zero, size: canvas)
    if count == 1 || layout == .auto { return full }
    let w = canvas.width, h = canvas.height
    if layout == .inset {
      return index == 0 ? full : CGRect(x: 0.68*w, y: 0.66*h, width: 0.29*w, height: 0.29*h)
    }
    let height = count > 2 ? h / 2 : h
    return CGRect(x: CGFloat(index % 2) * w / 2, y: CGFloat(index / 2) * height,
      width: w / 2, height: height)
  }

  static func fit(_ size: CGSize, orientation: CGAffineTransform, in rect: CGRect) -> CGAffineTransform {
    let box = CGRect(origin: .zero, size: size).applying(orientation)
    let scale = min(rect.width / box.width, rect.height / box.height)
    return orientation.concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(CGAffineTransform(translationX: rect.midX - box.midX * scale,
        y: rect.midY - box.midY * scale))
  }

  static func build(_ project: MovieProject, _ choice: MovieSelection) async throws -> Self {
    let plan = project.timeline(choice)
    let voices = project.soundTracks(choice)
    guard !voices.isEmpty else { throw Failure("Выберите звуковую дорожку.") }
    guard plan.shots.contains(where: { !$0.images.isEmpty }) else {
      throw Failure("Выберите хотя бы один доступный видеоисточник.")
    }
    let media = project.media
    let asset = AVMutableComposition()
    let canvas = CGSize(width: choice.height * 16 / 9, height: choice.height)
    let frameDuration = CMTime(value: 1, timescale: Int32(choice.fps))
    let background = CGColor(red: 0.08, green: 0.11, blue: 0.17, alpha: 1)
    // Preserve both 48 kHz audio samples and 60,000 Hz capture timestamps.
    // AVPlayer can silently suppress video if even a fraction of a sample
    // at the end of the composition has no video instruction.
    let timeScale: CMTimeScale = 240_000
    let endTime = try await media.asset.load(.duration)
    func time(_ seconds: Double) -> CMTime {
      CMTime(seconds: seconds, preferredTimescale: timeScale)
    }
    func add(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
      guard let track = asset.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw Failure("Не удалось создать дорожку.") }
      if type == .video { track.naturalTimeScale = timeScale }
      track.preferredTransform = .identity
      return track
    }
    let mix = AVMutableAudioMix()
    var params = [AVAudioMixInputParameters]()
    for voice in voices {
      try Task.checkCancellation()
      let track = try add(.audio)
      let range = try await voice.audio.load(.timeRange)
      try track.insertTimeRange(range, of: voice.audio, at: .zero)
      let param = AVMutableAudioMixInputParameters(track: track)
      param.setVolume(1 / Float(voices.count), at: .zero)
      params.append(param)
    }
    mix.inputParameters = params
    var instructions = [AVVideoCompositionInstructionProtocol]()
    var slots = [AVMutableCompositionTrack]()
    var inputs = [project.audioFile]
    if project.journalFile != project.audioFile { inputs.append(project.journalFile) }
    var used = Set(inputs.map(\.id))
    for shot in plan.shots {
      try Task.checkCancellation()
      let start = time(shot.range.lowerBound)
      let end = shot.range.upperBound == media.duration ? endTime : time(shot.range.upperBound)
      let span = CMTimeRange(start: start, end: end)
      if span.isEmpty { continue }
      var layers = [AVVideoCompositionLayerInstruction]()
      for index in 0..<max(1, shot.images.count) {
        if index == slots.count { slots.append(try add(.video)) }
        let track = slots[index]
        let transform: CGAffineTransform
        if shot.images.isEmpty {
          let card = project.card
          try track.insertTimeRange(card.range, of: card.track, at: start)
          track.scaleTimeRange(CMTimeRange(start: start, duration: card.range.duration), toDuration: span.duration)
          transform = fit(CGSize(width: 1280, height: 720), orientation: .identity,
            in: CGRect(origin: .zero, size: canvas))
        } else {
          let part = project.parts[shot.images[index]]
          guard let source = part.track, let interval = part.interval, let stamp = part.stamp else {
            throw Failure("Не найден \(part.url.lastPathComponent).")
          }
          if used.insert(stamp.id).inserted { inputs.append(stamp) }
          let offset = time(part.sourceStart + shot.range.lowerBound - interval.range.lowerBound)
          do {
            try track.insertTimeRange(CMTimeRange(start: offset, duration: span.duration), of: source, at: start)
          } catch { throw Failure(part.url.lastPathComponent + " — " + error.localizedDescription) }
          let rect = frame(choice.layout, index: index, count: shot.images.count, canvas: canvas)
          transform = fit(part.size, orientation: part.transform, in: rect)
        }
        if #available(macOS 26, *) {
          var config = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
          config.setTransform(transform, at: start)
          layers.append(AVVideoCompositionLayerInstruction(configuration: config))
        } else {
          let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
          layer.setTransform(transform, at: start)
          layers.append(layer)
        }
      }
      layers.reverse() // AVFoundation draws the first layer on top.
      if #available(macOS 26, *) {
        instructions.append(AVVideoCompositionInstruction(configuration: .init(
          backgroundColor: background, layerInstructions: layers, timeRange: span)))
      } else {
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = span
        step.backgroundColor = background
        step.layerInstructions = layers
        instructions.append(step)
      }
    }
    let video: AVVideoComposition
    if #available(macOS 26, *) {
      video = AVVideoComposition(configuration: .init(frameDuration: frameDuration,
        instructions: instructions, renderSize: canvas))
    } else {
      let mutable = AVMutableVideoComposition()
      mutable.renderSize = canvas
      mutable.frameDuration = frameDuration
      mutable.instructions = instructions
      video = mutable
    }
    return Self(asset: asset, video: video, original: media.asset, audio: mix, inputs: inputs, fps: choice.fps,
      endTime: endTime, card: project.card)
  }
}
