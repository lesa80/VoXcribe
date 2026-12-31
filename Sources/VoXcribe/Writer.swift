import AVFoundation
import Foundation

// File export retries on backpressure. Real-time video drops the frame and waits for a key frame.
struct SampleSink {
  let append: (CMSampleBuffer) throws -> Bool
  let finish: () -> Void

  init(_ writer: AVAssetWriter, _ input: AVAssetWriterInput) {
    if #available(macOS 26, *) {
      let receiver = writer.inputReceiver(for: input)
      append = { try receiver.appendImmediately(CMReadySampleBuffer(unsafeBuffer: $0)) }
      finish = { receiver.finish() }
    } else {
      writer.add(input)
      append = { sample in
        guard input.isReadyForMoreMediaData else { return false }
        guard input.append(sample) else { throw writer.error ?? Failure("Ошибка записи данных.") }
        return true
      }
      finish = { input.markAsFinished() }
    }
  }

  static func start(_ writer: AVAssetWriter) throws {
    if #available(macOS 26, *) {
      try writer.start()
    } else if !writer.startWriting() {
      throw writer.error ?? Failure("Не удалось начать запись файла.")
    }
    writer.startSession(atSourceTime: .zero)
  }
}

struct MeetingManifest: Codable {
  var names = [Int: String]()
  var mix: Bool
  var int16: Bool? = nil
  static let file = "meeting.json"
  func persist(_ dir: URL) throws {
    try JSONEncoder().encode(self).write(to: dir.appending(path: Self.file), options: .atomic)
  }
  static func load(_ dir: URL) throws -> Self? {
    let path = dir.appending(path: file)
    guard FileManager.default.fileExists(atPath: path.path) else { return nil }
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
  }
}

struct Export {
  static let journalFile = "room.json"
  static let screenFile = "screen.json"
  static func screenURL(for audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension(screenFile)
  }
  static func videoJournal(for audio: URL) -> URL {
    let local = screenURL(for: audio)
    return FileManager.default.fileExists(atPath: local.path) ? local : journalURL(for: audio)
  }
  static func journalURL(for audio: URL) -> URL {
    audio.deletingPathExtension().appendingPathExtension("jitsi.json")
  }
  static func videoFiles(in folder: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      .filter { url in
        guard url.lastPathComponent.hasSuffix(".jitsi.mp4") || url.lastPathComponent.hasSuffix(".screen.mp4") else { return false }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return attributes.isRegularFile == true && attributes.isSymbolicLink == false
      }
  }
  static func videoURL(for audio: URL, suffix: String) -> URL {
    let stem = audio.deletingPathExtension().lastPathComponent
    return audio.deletingLastPathComponent().appendingPathComponent(stem + " · " + suffix)
  }
  let folder: URL
  enum Destination: Codable {
    case chosen(URL)
    case derived(URL)
    case automatic(Date, directory: URL, prefix: String = "Запись")

    func resolve() throws -> URL {
      switch self {
      case .chosen(let url), .derived(let url): return url
      case .automatic(let date, let directory, let prefix):
        try RecordingFolder.prepare(directory)
        return directory.appendingPathComponent(Self.filename(date, prefix) + ".m4a")
      }
    }

    static func filename(_ date: Date, _ title: String) -> String {
      let fmt = DateFormatter()
      fmt.locale = Locale(identifier: "en_US_POSIX")
      fmt.dateFormat = "yyyy-MM-dd HH-mm-ss"
      return fmt.string(from: date) + " " + title
    }
  }
  let destination: Destination
  // A merge can copy large source files directly to their final names.
  var videoSources = [String: RecordingTrash.File]()
  static let labels = ["Микрофон", "Система"]
  static func samples(_ floats: [Float], start: Int, fmt: CMAudioFormatDescription) throws
    -> CMSampleBuffer
  {
    let bytes = floats.count * 4
    var block: CMBlockBuffer?
    guard
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block
      ) == 0, let block
    else { throw Failure("Недостаточно памяти.") }
    let status = floats.withUnsafeBytes {
      CMBlockBufferReplaceDataBytes(
        with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
    }
    var packet: CMSampleBuffer?
    guard status == 0,
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: floats.count,
        presentationTimeStamp: CMTime(value: Int64(start), timescale: 48000),
        packetDescriptions: nil, sampleBufferOut: &packet) == 0, let packet
    else { throw Failure("Ошибка создания блока аудио.") }
    return packet
  }
  func save(
    trackLabels: [Int: String] = [:], meetingMix: Bool? = nil,
    progress: @escaping @Sendable (Int) -> Void = { _ in }
  ) async throws -> URL {
    var labels = [String]()
    var handles = [(FileHandle, Bool)]()
    var frames =
      Int((try? String(contentsOf: folder.appendingPathComponent("frames"), encoding: .utf8)) ?? "")
      ?? 0
    let manifest = try MeetingManifest.load(folder)
    let local = folder.appendingPathComponent(Self.screenFile)
    let screen = manifest == nil && FileManager.default.fileExists(atPath: local.path)
    let journal = screen ? local : folder.appendingPathComponent(Self.journalFile)
    let names = manifest?.names ?? trackLabels
    let meeting = manifest != nil || meetingMix != nil
    let keys =
      names.isEmpty && !meeting
      ? [0, 1]
      : names.keys.sorted {
        (names[$0] == MeetingLabel.backup ? Int.max : $0)
          < (names[$1] == MeetingLabel.backup ? Int.max : $1)
      }
    for i in keys {
      let file = folder.appendingPathComponent("\(i).pcm")
      guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        bytes > 0 || (meeting && frames > 0 && names[i] != MeetingLabel.backup)
      else {
        continue
      }
      let packed = manifest?.int16 == true && i >= 2
      frames = max(frames, bytes / (packed ? 2 : 4))
      labels.append(names[i] ?? Self.labels[i])
      handles.append((try FileHandle(forReadingFrom: file), packed))
    }
    defer { for (h, _) in handles { try? h.close() } }
    // An otherwise silent room can still have a presentation. Keep its audio timeline.
    if handles.isEmpty, manifest != nil || screen, frames > 0, try !Self.videoFiles(in: folder).isEmpty {
      return try await encode(labels: ["Без звука"], frames: frames, meeting: true, makeMix: false,
        journal: journal, progress: progress) { range in
          [[Float](repeating: 0, count: range.count)]
        }
    }
    guard !handles.isEmpty else {
      throw Failure("Нет аудиоданных. Проверьте разрешения и выбранные устройства.")
    }

    let makeMix =
      meeting
      ? (manifest?.mix ?? meetingMix ?? false) && labels.contains { $0 != MeetingLabel.backup }
      : handles.count >= 2
    return try await encode(
      labels: labels, frames: frames, meeting: meeting, makeMix: makeMix,
      journal: manifest != nil || screen ? journal : nil, progress: progress
    ) { range in
      try handles.map { h, packed -> [Float] in
        let data = try h.read(upToCount: range.count * (packed ? 2 : 4)) ?? Data()
        var buf = [Float](repeating: 0, count: range.count)
        if packed {
          data.withUnsafeBytes { bytes in
            for i in 0..<(bytes.count / 2) {
              buf[i] = Float(bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768
            }
          }
        } else {
          _ = buf.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        }
        return buf
      }
    }
  }

  static func checkSpace(_ directory: URL, bytes: Int64) throws {
    let values = try? directory.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey
    ])
    if let free = values?.volumeAvailableCapacityForImportantUsage, free < bytes + 64_000_000 {
      throw Failure(
        "Недостаточно свободного места на диске. Освободите место или выберите другую папку.")
    }
  }

  func encode(
    labels sourceLabels: [String], frames: Int, meeting: Bool, makeMix: Bool,
    journal: URL? = nil, progress: @escaping @Sendable (Int) -> Void = { _ in }, read: (Range<Int>) async throws -> [[Float]]
  ) async throws -> URL {
    let fm = FileManager.default
    var labels = sourceLabels
    let speaking = labels.indices.filter { labels[$0] != MeetingLabel.backup }
    if makeMix {
      let mix = labels.contains { $0.hasPrefix(MeetingLabel.telemost) } ? MeetingLabel.telemostMix : MeetingLabel.mix
      labels.insert(meeting ? mix : "Микс", at: 0)
    }
    let dest = try destination.resolve()
    try Self.checkSpace(
      dest.deletingLastPathComponent(),
      bytes: Int64(Double(frames) / 48000 * 14000 * Double(labels.count)))
    let tmp = dest.deletingLastPathComponent().appendingPathComponent(
      ".vox-\(UUID().uuidString).m4a")
    defer { try? fm.removeItem(at: tmp) }
    let writer = try AVAssetWriter(outputURL: tmp, fileType: .m4a)
    let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: true)!
      .formatDescription
    var sinks = [SampleSink]()
    let inputs = try labels.map { name -> AVAssetWriterInput in
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48000,
          AVEncoderBitRateKey: 96000,
        ], sourceFormatHint: format)
      let title = AVMutableMetadataItem()
      title.identifier = .commonIdentifierTitle
      title.value = name as NSString
      if makeMix && sinks.isEmpty {
        let marker = AVMutableMetadataItem()
        marker.identifier = .commonIdentifierDescription
        marker.value = Media.mixMarker as NSString
        input.metadata = [title, marker]
      } else {
        input.metadata = [title]
      }
      guard writer.canAdd(input) else { throw Failure("Не удалось добавить дорожку \(name).") }
      sinks.append(SampleSink(writer, input))
      return input
    }
    if inputs.count > 1 {
      let group = AVAssetWriterInputGroup(inputs: inputs, defaultInput: inputs.first)
      guard writer.canAdd(group) else { throw Failure("Не удалось объединить дорожки в M4A.") }
      writer.add(group)
    }
    try SampleSink.start(writer)
    defer { if writer.status == .writing { writer.cancelWriting() } }
    var percent = -1
    for start in stride(from: 0, to: frames, by: 8192) {
      let value = Int(100 * Double(start) / Double(frames))
      if value != percent {
        percent = value
        progress(value)
      }
      let count = min(8192, frames - start)
      try Task.checkCancellation()
      var buffers = try await read(start..<(start + count))
      if makeMix && meeting {
        var mix = [Float](repeating: 0, count: count)
        for j in speaking {
          let b = buffers[j]
          for i in 0..<count { mix[i] += b[i] }
        }
        for i in 0..<count { mix[i] = max(-1, min(1, mix[i])) }
        buffers.insert(mix, at: 0)
      } else if makeMix {
        buffers.insert(zip(buffers[0], buffers[1]).map { ($0 + $1) * 0.5 }, at: 0)
      }
      for (i, sink) in sinks.enumerated() {
        let deadline = Date().addingTimeInterval(12)
        let sample = try Self.samples(buffers[i], start: start, fmt: format)
        while try !sink.append(sample) {
          guard writer.status == .writing, Date() < deadline else {
            throw writer.error ?? Failure("Тайм-аут сборки M4A.")
          }
          try await Task.sleep(nanoseconds: 1_000_000)
        }
      }
    }
    for sink in sinks { sink.finish() }
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure("Файл не записан.") }
    let check = try await Media(tmp)
    guard check.tracks.count == inputs.count, abs(check.duration - Double(frames) / 48000) < 0.2
    else { throw Failure("Не все дорожки сохранены.") }
    // Publish the audio last. Roll back only files created by this attempt.
    var videos = videoSources
    if journal != nil {
      for url in try Self.videoFiles(in: folder) {
        videos[url.lastPathComponent] = try RecordingTrash.File(url)
      }
    }
    func publish(_ audio: URL) throws {
      var created = [URL]()
      do {
        for (suffix, video) in videos {
          try Task.checkCancellation()
          try video.validate()
          let target = Self.videoURL(for: audio, suffix: suffix)
          try fm.copyItem(at: video.id, to: target)
          created.append(target)
          try video.validate()
          guard try RecordingTrash.File(target).size == video.size else {
            throw Failure("Не удалось проверить копию видео.")
          }
        }
        if let journal, fm.fileExists(atPath: journal.path) {
          let target = journal.lastPathComponent == Self.screenFile ? Self.screenURL(for: audio) : Self.journalURL(for: audio)
          try fm.copyItem(at: journal, to: target)
          created.append(target)
        }
        try Task.checkCancellation()
        try fm.moveItem(at: tmp, to: audio)
      } catch {
        for url in created { try? fm.removeItem(at: url) }
        throw error
      }
    }
    if case .chosen = destination {
      try publish(dest)
      return dest
    }
    var index = 1
    while true {
      let candidate = Self.availableURL(dest, from: &index)
      do {
        try publish(candidate)
        return candidate
      } catch let error as CocoaError where error.code == .fileWriteFileExists {
        continue
      }
    }
  }

  // Preview and export use the same numbering, including orphaned transcripts.
  static func availableURL(_ dest: URL, from index: inout Int) -> URL {
    let fm = FileManager.default
    let stem = dest.deletingPathExtension().lastPathComponent
    while true {
      let name = index == 1 ? stem : "\(stem) (\(index))"
      let base = dest.deletingLastPathComponent().appendingPathComponent(name)
      index += 1
      let candidate = base.appendingPathExtension("m4a")
      if !fm.fileExists(atPath: candidate.path),
        !fm.fileExists(atPath: Self.journalURL(for: candidate).path),
        !fm.fileExists(atPath: Self.screenURL(for: candidate).path),
        !fm.fileExists(atPath: base.appendingPathExtension("screen.mp4").path),
        !fm.fileExists(atPath: base.appendingPathExtension("txt").path)
      {
        return candidate
      }
    }
  }
}
