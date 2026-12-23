import AVFoundation
import Foundation

enum MovieExport {
  static func destination(for url: URL) -> URL {
    let root = url.deletingPathExtension().lastPathComponent + " — Видео"
    let folder = url.deletingLastPathComponent()
    var index = 1
    while true {
      let name = index == 1 ? root : "\(root) (\(index))"
      let path = folder.appendingPathComponent(name + ".mp4")
      if !FileManager.default.fileExists(atPath: path.path) { return path }
      index += 1
    }
  }

  private static func validate(_ movie: MovieComposition) throws {
    for file in movie.inputs {
      do { try file.validate() }
      catch { throw Failure("Исходный файл изменён или недоступен — " + file.id.lastPathComponent) }
    }
  }

  // Interleave independent readers by timestamp. Never buffer more than one
  // unsubmitted sample per stream, even when the encoder applies backpressure.
  private final class Stream {
    let reader: AVAssetReader
    let sink: SampleSink
    let read: () async throws -> CMSampleBuffer?
    let fps: Int32
    let frameCount: Int
    private var previous: CMSampleBuffer?
    private var upcoming: CMSampleBuffer?
    private var exhausted = false
    var sample: CMSampleBuffer?
    var ended = false
    var count = 0
    var seconds = 0.0

    init(_ movie: MovieComposition, _ writer: AVAssetWriter, video: Bool) async throws {
      let output: AVAssetReaderOutput
      let input: AVAssetWriterInput
      let reader = try AVAssetReader(asset: movie.asset)
      self.reader = reader
      fps = video ? Int32(movie.fps) : 0
      frameCount = Int(ceil(movie.duration * Double(movie.fps)))
      if video {
        let tracks = try await movie.asset.loadTracks(withMediaType: .video)
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        frames.videoComposition = movie.video
        output = frames
        let size = movie.video.renderSize
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width),
          AVVideoHeightKey: Int(size.height), AVVideoCompressionPropertiesKey: [
            AVVideoExpectedSourceFrameRateKey: movie.fps,
            AVVideoAverageBitRateKey: size.height == 720 ? 3_000_000 : 6_000_000,
            AVVideoMaxKeyFrameIntervalKey: movie.fps * 2]])
      } else {
        let tracks = try await movie.asset.loadTracks(withMediaType: .audio)
        let sound = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
        sound.audioMix = movie.audio
        output = sound
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
          AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128000])
      }
      guard reader.canAdd(output), writer.canAdd(input) else {
        throw Failure("Не удалось подготовить дорожки для MP4.")
      }
      sink = SampleSink(writer, input)
      reader.timeRange = CMTimeRange(start: .zero, duration: movie.endTime)
      if #available(macOS 26, *) {
        let provider = reader.outputProvider(for: output)
        read = {
          guard let packet = try await provider.next() else { return nil }
          return packet.withUnsafeSampleBuffer { $0 }
        }
        try reader.start()
      } else {
        reader.add(output)
        read = { output.copyNextSampleBuffer() }
        guard reader.startReading() else { throw reader.error ?? Failure("Не удалось начать чтение.") }
      }
    }

    // AVFoundation can coalesce repeated frames (especially static slides).
    // Reuse the image buffer with an exact output timestamp, without decoding it again.
    private func next() async throws -> CMSampleBuffer? {
      guard fps > 0 else { return try await read() }
      if count >= frameCount {
        // Consume any trailing partial frame so the reader can finish.
        while !exhausted {
          try Task.checkCancellation()
          exhausted = try await read() == nil
        }
        return nil
      }
      let time = CMTime(value: Int64(count), timescale: fps)
      while true {
        if upcoming == nil && !exhausted {
          upcoming = try await read()
          exhausted = upcoming == nil
        }
        guard let next = upcoming, next.presentationTimeStamp <= time else { break }
        previous = next
        upcoming = nil
      }
      guard let frame = previous, let pixels = frame.imageBuffer, let format = frame.formatDescription else {
        throw Failure("Не удалось получить первый кадр.")
      }
      var stamp = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: fps),
        presentationTimeStamp: time, decodeTimeStamp: .invalid)
      var result: CMSampleBuffer?
      guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels,
        formatDescription: format, sampleTiming: &stamp, sampleBufferOut: &result) == noErr,
        let result else { throw Failure("Не удалось подготовить кадр MP4.") }
      return result
    }

    func submit() async throws -> Bool {
      if sample == nil { sample = try await next() }
      guard let sample else {
        if let error = reader.error { throw error }
        guard count > 0, reader.status == .completed else { throw Failure("Пустая или неполная дорожка.") }
        ended = true
        sink.finish()
        return true
      }
      guard try sink.append(sample) else { return false }
      seconds = sample.presentationTimeStamp.seconds
      self.sample = nil
      count += 1
      return true
    }
  }

  static func save(_ movie: MovieComposition, to url: URL,
    progress: @escaping @Sendable (Int) -> Void) async throws {
    try Task.checkCancellation()
    let fm = FileManager.default
    guard !fm.fileExists(atPath: url.path) else { throw Failure("Файл уже существует. Выберите другое имя.") }
    let folder = url.deletingLastPathComponent()
    try validate(movie)
    try Export.checkSpace(folder, bytes: Int64(movie.duration * (movie.video.renderSize.height == 720 ? 400_000 : 800_000)))
    let tmp = folder.appendingPathComponent(".\(UUID().uuidString).mp4")
    defer { try? fm.removeItem(at: tmp) }
    do {
      try await render(movie, to: tmp, progress: progress)
    } catch {
      try Task.checkCancellation()
      try validate(movie)
      throw error
    }
    try Task.checkCancellation()
    let asset = AVURLAsset(url: tmp)
    let (readable, duration) = try await asset.load(.isReadable, .duration)
    guard readable, abs(duration.seconds - movie.duration) <= 1 / Double(movie.fps) + 0.05,
      try await asset.loadTracks(withMediaType: .audio).count == 1,
      try await asset.loadTracks(withMediaType: .video).count == 1
    else { throw Failure("Не удалось подтвердить длительность и состав дорожек MP4.") }
    try validate(movie)
    try Task.checkCancellation()
    try fm.moveItem(at: tmp, to: url)
    progress(100)
  }

  private static func render(_ movie: MovieComposition, to tmp: URL,
    progress: @escaping @Sendable (Int) -> Void) async throws {
    let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
    defer { if writer.status == .writing { writer.cancelWriting() } }
    let video = try await Stream(movie, writer, video: true)
    let audio = try await Stream(movie, writer, video: false)
    try SampleSink.start(writer)
    var last = -1
    var lastWrite = ContinuousClock.now
    while !video.ended || !audio.ended {
      try Task.checkCancellation()
      guard writer.status == .writing else { throw writer.error ?? Failure("Ошибка записи MP4.") }
      let videoFirst = audio.ended || (!video.ended && video.seconds <= audio.seconds)
      let first = videoFirst ? video : audio
      let other = videoFirst ? audio : video
      var wrote = try await first.submit()
      if !wrote && !other.ended { wrote = try await other.submit() }
      if wrote { lastWrite = .now }
      else {
        guard lastWrite.duration(to: .now) < .seconds(30) else {
          throw Failure("Кодировщик перестал принимать данные.")
        }
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      let percent = min(99, Int(100 * video.seconds / movie.duration))
      if percent != last {
        last = percent
        progress(percent)
      }
    }
    writer.endSession(atSourceTime: movie.endTime)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure("Не удалось записать MP4.") }
  }
}
