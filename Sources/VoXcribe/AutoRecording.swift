import Foundation

/// One PCM track on the common 48 kHz clock. Muted intervals are sparse holes.
final class PCMTrack {
  private let file: FileHandle
  private(set) var written: Int64 = 0
  private let width: Int
  init(_ url: URL, int16: Bool = false) throws {
    width = int16 ? 2 : 4
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else {
      throw Failure("Не удалось создать дорожку.")
    }
    file = try FileHandle(forWritingTo: url)
  }
  func append(_ data: Data, at time: Double) throws {
    let pos = Int64((time * 48000).rounded())
    if pos - written > 96 || (written == 0 && pos > 0) {
      try file.seek(toOffset: UInt64(pos) * UInt64(width))
      written = pos
    }
    let skip = written - pos > 96 ? Int(written - pos) * width : 0
    guard skip < data.count else { return }
    try file.write(contentsOf: data.dropFirst(skip))
    written += Int64((data.count - skip) / width)
  }
  func finish(limit: Int64? = nil) throws {
    if let limit, written > limit { try file.truncate(atOffset: UInt64(limit) * UInt64(width)) }
    try file.synchronize()
    try file.close()
  }
}

struct AudioClip {
  let folder: URL
  let started: Date
  let directory: URL
  var verifier: SpeechVerifier?
  func save(keepSource: Bool = false, into target: URL? = nil) async throws -> URL? {
    if let verifier, try await !verifier.verify(folder) {
      // This UUID directory belongs only to this automatic recording.
      guard UUID(uuidString: folder.lastPathComponent) != nil else {
        throw Failure("Не удалось проверить каталог временной записи.")
      }
      try FileManager.default.removeItem(at: folder)
      return nil
    }
    let file = try await Export(
      folder: folder, destination: .automatic(started, directory: target ?? directory)
    ).save()
    if !keepSource { try? FileManager.default.removeItem(at: folder) }
    return file
  }
}

struct AutoStatus {
  var folder: URL?
  var duration: Double?
  var silence: Int = 0
  var finished = [AudioClip]()
  var noiseDB: Int?
  var checking = false
}

/// Accessed only on the recorder queue. While waiting, all sound stays in bounded RAM.
final class AutoSegments {
  static var durationSetting: Int {
    let seconds = UserDefaults.standard.integer(forKey: "stopAfter")
    return [15, 30, 60, 120].contains(seconds) ? seconds : 30
  }
  private let timeout: Double
  private let root: URL
  var directory: URL
  let verifier: SpeechVerifier
  private var buffer = [SpeechPacket]()
  private var floor = MicrophoneFloor()
  private var activity = [-100.0, -100.0]
  private var checkedThrough = 0.0
  private var sequence = 0
  private var checking: Int?
  private var detecting = true
  // Capture and pre-roll always include all connected tracks. Only selected sources
  // may start a clip or extend the silence deadline.
  private var triggers: Set<Int> = [0, 1]
  private var armedAt = [0.0, 0.0]

  func setTriggers(_ ids: Set<Int>, at time: Double) {
    guard ids != triggers else { return }
    for id in triggers.symmetricDifference(ids) {
      activity[id] = -100
      armedAt[id] = time
    }
    triggers = ids
    // Invalidate any mixed probe already being verified, and retry retained sources.
    checking = nil
    checkedThrough = max(0, checkedThrough - 1.5)
  }

  private var clip: AudioClip?
  private var tracks = [Int: PCMTrack]()
  private var start = 0.0
  private var lastSpeech = 0.0
  private var finished = [AudioClip]()

  init(
    root: URL, directory: URL, verifier: SpeechVerifier = SpeechVerifier(),
    timeout: Double = Double(AutoSegments.durationSetting)
  ) {
    self.timeout = timeout
    self.root = root
    self.directory = directory
    self.verifier = verifier
  }

  // Called on the recorder queue. Keep writing the same tracks and invalidate any pending probe.
  func setDetection(_ enabled: Bool, at time: Double) -> Bool {
    detecting = enabled
    checking = nil
    checkedThrough = time
    activity = [-100, -100]
    buffer.removeAll()
    if enabled {
      lastSpeech = time
    } else {
      // Once the user takes over, keep the file even if the final speech check would reject it.
      clip?.verifier = nil
    }
    return clip != nil
  }

  // The detector may have opened a clip since the UI last polled it.
  func startManual(at time: Double) throws {
    if clip == nil {
      let folder = try makeFolder()
      start = time
      clip = AudioClip(folder: folder, started: Date(), directory: directory)
    }
    _ = setDetection(false, at: time)
  }

  private func makeFolder() throws -> URL {
    let folder = root.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder
  }

  func disconnect(_ id: Int) {
    if id == 0 { floor = MicrophoneFloor() }
    activity[id] = -100
    buffer.removeAll { $0.id == id }
    checking = nil
    checkedThrough = max(0, checkedThrough - 1.5)
  }

  func receive(id: Int, data: Data, time: Double, rms: Float) throws {
    let packet = SpeechPacket(id: id, time: time, data: data)
    if clip != nil { try write(packet) }
    guard detecting else { return }
    if id == 0 { floor.observe(rms: rms, seconds: packet.duration) }
    let threshold: Float = id == 0 ? floor.trigger : 0.0007
    if triggers.contains(id), time >= armedAt[id], rms >= threshold { activity[id] = packet.end }
    buffer.append(packet)
    if let first = buffer.first, first.end < packet.end - 9 { prune(at: packet.end) }
  }

  private func prune(at time: Double) {
    if let first = buffer.first, first.end < time - 8 {
      buffer.removeAll { $0.end < time - 8 }
    }
  }

  /// At most one model request at a time, with overlap for speech across window boundaries.
  func nextProbe(at time: Double) -> SpeechProbe? {
    guard detecting, checking == nil, time - checkedThrough >= 1.5 else { return nil }
    let from = max(0, time - 2.75)
    var active = [Int: Double]()
    for id in triggers where activity[id] > max(from, checkedThrough - 0.35) {
      active[id] = min(time, activity[id])
    }
    guard !active.isEmpty else { return nil }
    let blocks = buffer.filter { $0.end > from && active[$0.id] != nil && $0.time >= armedAt[$0.id] }
    guard !blocks.isEmpty else { return nil }
    checkedThrough = time
    sequence += 1
    checking = sequence
    return SpeechProbe(token: sequence, start: from, end: time, activity: active, blocks: blocks)
  }

  func accepts(_ probe: SpeechProbe) -> Bool { checking == probe.token }

  func complete(_ probe: SpeechProbe, speechAt: Double?) throws {
    guard accepts(probe) else { return }
    checking = nil
    guard let speechAt, let first = buffer.first, first.time <= speechAt else { return }
    lastSpeech = max(lastSpeech, speechAt)
    guard clip == nil else { return }
    let folder = try makeFolder()
    start = max(first.time, probe.start - 0.65)
    let end = buffer.last?.end ?? probe.end
    clip = AudioClip(
      folder: folder, started: Date().addingTimeInterval(start - end), directory: directory,
      verifier: verifier)
    for packet in buffer where packet.end > start { try write(packet) }
  }

  private func write(_ block: SpeechPacket) throws {
    guard let clip else { return }
    if tracks[block.id] == nil {
      tracks[block.id] = try PCMTrack(clip.folder.appendingPathComponent("\(block.id).pcm"))
    }
    try tracks[block.id]?.append(block.data, at: block.time - start)
  }

  func advance(to time: Double) throws {
    guard detecting else { return }
    prune(at: time)
    // Noise does not reset the 30 second timer. Allow an in-flight result to arrive.
    if clip != nil && time - lastSpeech >= timeout
      && (checking == nil || time - lastSpeech >= timeout + 4)
    {
      try finish(at: time, timedOut: true)
    }
  }

  func status(at time: Double) -> AutoStatus {
    defer { finished.removeAll() }
    return AutoStatus(
      folder: clip?.folder, duration: clip == nil ? nil : max(0, time - start), silence: max(0, Int(time - lastSpeech)),
      finished: finished, noiseDB: floor.decibels, checking: checking != nil)
  }

  func finish(at time: Double, timedOut: Bool = false) throws {
    buffer.removeAll()
    activity = [-100, -100]
    checking = nil
    checkedThrough = time
    guard let clip else { return }
    // On an explicit stop, preserve the last words still awaiting recognition.
    let trim = detecting && (timedOut || time - lastSpeech > 3.5)
    let end = trim ? min(time, lastSpeech + 0.8) : time
    let duration = max(0.01, end - start)
    let frames = Int64((duration * 48000).rounded())
    for track in tracks.values { try track.finish(limit: frames) }
    try String(frames).write(
      to: clip.folder.appendingPathComponent("frames"), atomically: true, encoding: .utf8)
    tracks.removeAll()
    finished.append(clip)
    self.clip = nil
  }
}
