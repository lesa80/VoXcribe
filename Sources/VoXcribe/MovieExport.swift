import AVFoundation
import Darwin
import Foundation

// Presets use the requested output cadence, including low-FPS screen shares.
// The editor, disk check and writer all use the same decimal kbit/s values.
struct MovieEncoding: Equatable, Codable {
  enum Codec: String, CaseIterable, Codable {
    case h264 = "H.264", hevc = "HEVC"
    var type: AVVideoCodecType { self == .hevc ? .hevc : .h264 }
  }
  enum Preset: String, CaseIterable, Codable {
    case compact = "Компактный", balanced = "Баланс", high = "Высокое качество", manual = "Вручную"
  }
  var codec = Codec.h264
  var preset = Preset.balanced
  var audioKbps = 96
  var manualKbps = 1200
  static let manualRange = 300...12_000

  func videoKbps(height: Int, fps: Int) -> Int {
    if preset == .manual { return manualKbps }
    let hd = height == 720
    let rates: (compact: Int, balanced: Int, high: Int)
    switch fps {
    case 5: rates = hd ? (400, 700, 1500) : (700, 1200, 3000)
    case 15: rates = hd ? (700, 1200, 2200) : (1200, 2200, 4500)
    default: rates = hd ? (1000, 1800, 3000) : (1800, 3500, 6000)
    }
    let rate = preset == .compact ? rates.compact : preset == .balanced ? rates.balanced : rates.high
    // HEVC presets target 75% of H.264, rounded to the same 100 kbit/s step as the slider.
    return codec == .hevc ? Int((Double(rate) * 0.75 / 100).rounded()) * 100 : rate
  }

  func estimatedBytes(duration: Double, height: Int, fps: Int, audioTracks: Int) -> Int64 {
    let kbps = videoKbps(height: height, fps: fps) + audioKbps * audioTracks
    return Int64(ceil(duration * Double(kbps) * 125))
  }
}

extension MovieComposition {
  var estimatedBytes: Int64 {
    presentation.style.encoding.estimatedBytes(duration: duration, height: Int(video.renderSize.height),
      fps: fps, audioTracks: 1 + presentation.extraTracks.count)
  }
}

enum MovieExport {
  static func destination(for url: URL, srt: Bool = false) -> URL {
    let root = url.deletingPathExtension().lastPathComponent + " — Видео"
    let folder = url.deletingLastPathComponent()
    var index = 1
    while true {
      let name = index == 1 ? root : "\(root) (\(index))"
      let path = folder.appendingPathComponent(name + ".mp4")
      if !FileManager.default.fileExists(atPath: path.path),
        !srt || !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".srt").path) {
        return path
      }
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
    let reader: AVAssetReader?
    let input: AVAssetWriterInput
    private let painter: MovieFramePainter?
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

    init(subtitles movie: MovieComposition, writer: AVAssetWriter) throws {
      reader = nil
      painter = nil
      fps = 0
      frameCount = 0
      let format = try MovieTimedText.format()
      let captions = movie.presentation.captions
      let names = movie.presentation.style.names
      input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
      input.extendedLanguageTag = "und"
      let title = AVMutableMetadataItem()
      title.identifier = .commonIdentifierTitle
      title.value = "Расшифровка" as NSString
      input.metadata = [title]
      guard writer.canAdd(input) else { throw Failure("Не удалось добавить субтитры в MP4.") }
      sink = SampleSink(writer, input)
      let group = AVAssetWriterInputGroup(inputs: [input], defaultInput: nil)
      guard writer.canAdd(group) else { throw Failure("Не удалось сделать субтитры отключаемыми.") }
      writer.add(group)
      var index = 0
      read = {
        guard index < captions.spans.count else { return nil }
        defer { index += 1 }
        return try MovieTimedText.sample(captions.spans[index], names: names, format: format)
      }
    }

    init(_ movie: MovieComposition, _ writer: AVAssetWriter, video: Bool, voice: Track? = nil) async throws {
      let output: AVAssetReaderOutput
      let encoding = movie.presentation.style.encoding
      let reader = try AVAssetReader(asset: voice == nil ? movie.asset : movie.original)
      painter = video && movie.presentation.style.draws
        ? try MovieFramePainter(size: movie.video.renderSize, presentation: movie.presentation) : nil
      self.reader = reader
      fps = video ? Int32(movie.fps) : 0
      frameCount = Int(ceil(movie.duration * Double(movie.fps)))
      if video {
        let tracks = try await movie.asset.loadTracks(withMediaType: .video)
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String: painter == nil ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA])
        frames.videoComposition = movie.video
        output = frames
        let size = movie.video.renderSize
        let settings: [String: Any] = [
          AVVideoCodecKey: encoding.codec.type, AVVideoWidthKey: Int(size.width),
          AVVideoHeightKey: Int(size.height), AVVideoCompressionPropertiesKey: [
            AVVideoExpectedSourceFrameRateKey: movie.fps,
            AVVideoAverageBitRateKey: encoding.videoKbps(height: Int(size.height), fps: movie.fps) * 1000,
            AVVideoMaxKeyFrameIntervalKey: movie.fps * (movie.fps == 5 ? 5 : 2)]]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
          throw Failure("Кодировщик не поддерживает выбранные параметры. Измените кодек или битрейт.")
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      } else {
        let pcm: [String: Any] = [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false]
        if let voice {
          output = AVAssetReaderTrackOutput(track: voice.audio, outputSettings: pcm)
        } else {
          let tracks = try await movie.asset.loadTracks(withMediaType: .audio)
          let sound = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
          sound.audioMix = movie.audio
          output = sound
        }
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
          AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: encoding.audioKbps * 1000])
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = (voice.map { MeetingLabel.display($0.label) } ?? "Общий микс") as NSString
        input.metadata = [title]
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
      if let painter { return try painter.paint(pixels, at: time, duration: CMTime(value: 1, timescale: fps)) }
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
        if let error = reader?.error { throw error }
        guard count > 0, reader == nil || reader?.status == .completed else { throw Failure("Пустая или неполная дорожка.") }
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

  // Capture the exact files synchronously, before the background export starts.
  // nil cancels the entire operation. An empty list allows only new files.
  static func afterSavePanel(_ movie: MovieComposition, at url: URL,
    confirmSRT: (URL) -> Bool) throws -> [RecordingTrash.File]? {
    var approved = [RecordingTrash.File]()
    let srt = url.deletingPathExtension().appendingPathExtension("srt")
    for path in movie.presentation.style.subtitles == .srt ? [url, srt] : [url] {
      guard FileManager.default.fileExists(atPath: path.path) else { continue }
      guard let existing = try? RecordingTrash.File(path) else {
        throw Failure("Нельзя заменить «\(path.lastPathComponent)». Выберите обычный файл.")
      }
      if path == srt && !confirmSRT(path) { return nil }
      approved.append(existing)
    }
    return approved
  }

  private struct Target {
    let url: URL
    let previous: RecordingTrash.File?

    init(_ url: URL, approved: [RecordingTrash.File], movie: MovieComposition) throws {
      self.url = url
      previous = approved.first { $0.id == url }
      if let previous {
        guard !movie.inputs.contains(where: { $0.sameFile(as: previous) }) else {
          throw Failure("Нельзя заменить исходник видео. Выберите другое имя.")
        }
        try previous.validate()
      } else if FileManager.default.fileExists(atPath: url.path) {
        throw Failure("Файл «\(url.lastPathComponent)» уже существует. Выберите другое имя.")
      }
    }

    // Staged files are in the destination folder. Never remove the old movie
    // before the new one is ready, and never overwrite a late arrival.
    func install(_ staged: URL) throws {
      if let previous {
        try previous.validate()
        try Self.replace(staged, at: url)
      } else {
        try FileManager.default.moveItem(at: staged, to: url)
      }
    }

    static func replace(_ staged: URL, at url: URL) throws {
      if rename(staged.path, url.path) != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  }

  private static func publish(_ staged: URL, video: Target, subtitles: Target?, data: Data?) throws {
    guard let subtitles, let data else {
      try video.install(staged)
      return
    }
    try video.previous?.validate()
    let fm = FileManager.default
    let temporary = staged.deletingPathExtension().appendingPathExtension("srt")
    let backup = temporary.appendingPathExtension("backup")
    try data.write(to: temporary, options: .withoutOverwriting)
    defer { try? fm.removeItem(at: temporary) }
    let written = try RecordingTrash.File(temporary)
    if let old = subtitles.previous {
      try old.validate()
      try fm.copyItem(at: old.id, to: backup)
    }
    var keepBackup = false
    defer {
      if subtitles.previous != nil && !keepBackup { try? fm.removeItem(at: backup) }
    }
    try Task.checkCancellation()
    try subtitles.install(temporary)
    do {
      try video.install(staged)
    } catch {
      // Roll back only our own SRT if the MP4 could not be committed.
      if let current = try? RecordingTrash.File(subtitles.url), current.sameVersion(as: written) {
        if subtitles.previous == nil {
          try fm.removeItem(at: subtitles.url)
        } else {
          do { try Target.replace(backup, at: subtitles.url) }
          catch { keepBackup = true }
        }
      } else {
        keepBackup = subtitles.previous != nil
      }
      if keepBackup {
        throw Failure("Видео не сохранено. Предыдущие субтитры остались в \(backup.path).")
      }
      throw error
    }
  }

  static func save(_ movie: MovieComposition, to url: URL, replacing approved: [RecordingTrash.File] = [],
    progress: @escaping @Sendable (Int) -> Void) async throws {
    try Task.checkCancellation()
    let fm = FileManager.default
    let video = try Target(url, approved: approved, movie: movie)
    let folder = url.deletingLastPathComponent()
    let options = movie.presentation
    let srt = url.deletingPathExtension().appendingPathExtension("srt")
    let subtitles = options.style.subtitles == .srt ? try Target(srt, approved: approved, movie: movie) : nil
    if options.style.needsText && options.captions.lines.isEmpty {
      throw Failure("Для выбранного оформления нужна расшифровка с метками времени.")
    }
    try validate(movie)
    // Allow for rate control, container metadata and timed text.
    let estimate = movie.estimatedBytes
    try Export.checkSpace(folder, bytes: estimate + estimate / 10)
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
      try await asset.loadTracks(withMediaType: .audio).count == 1 + options.extraTracks.count,
      try await asset.loadTracks(withMediaType: .subtitle).count == (options.style.subtitles == .embedded ? 1 : 0),
      try await asset.loadTracks(withMediaType: .video).count == 1
    else { throw Failure("Не удалось подтвердить длительность и состав дорожек MP4.") }
    try validate(movie)
    try Task.checkCancellation()
    let data = subtitles.map { _ in Data(options.captions.srt(names: options.style.names).utf8) }
    try publish(tmp, video: video, subtitles: subtitles, data: data)
    progress(100)
  }

  private static func render(_ movie: MovieComposition, to tmp: URL,
    progress: @escaping @Sendable (Int) -> Void) async throws {
    let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
    defer { if writer.status == .writing { writer.cancelWriting() } }
    let video = try await Stream(movie, writer, video: true)
    let audio = try await Stream(movie, writer, video: false)
    var streams = [video, audio]
    for voice in movie.presentation.extraTracks {
      try Task.checkCancellation()
      streams.append(try await Stream(movie, writer, video: false, voice: voice))
    }
    if streams.count > 2 {
      let group = AVAssetWriterInputGroup(inputs: streams.dropFirst().map(\.input), defaultInput: audio.input)
      guard writer.canAdd(group) else { throw Failure("Не удалось сгруппировать звуковые дорожки.") }
      writer.add(group)
    }
    if movie.presentation.style.subtitles == .embedded {
      streams.append(try Stream(subtitles: movie, writer: writer))
    }
    try SampleSink.start(writer)
    var last = -1
    var lastWrite = ContinuousClock.now
    while !streams.isEmpty {
      try Task.checkCancellation()
      guard writer.status == .writing else { throw writer.error ?? Failure("Ошибка записи MP4.") }
      // A sparse subtitle track or a busy encoder must not block the other streams.
      streams.sort { $0.seconds < $1.seconds }
      var wrote = false
      for stream in streams {
        if try await stream.submit() {
          wrote = true
          if stream.ended { streams.removeAll { $0 === stream } }
          break
        }
      }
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
