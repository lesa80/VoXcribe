import Foundation

// Owned by a single analysis queue. The recorder never waits on this process.
private final class LiveWorker {
  private let task = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let model: SpeechModel
  private let language: String
  private var pending = Data()

  init(model: SpeechModel, language: String, binary: URL) throws {
    self.model = model
    self.language = language
    task.executableURL = binary
    task.arguments = ["--asr-server"]
    task.standardInput = input
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    task.qualityOfService = .utility
    try task.run()
  }

  func stop() {
    if task.isRunning { task.terminate() }
  }
  deinit { try? input.fileHandleForWriting.close(); stop() }

  func decode(_ samples: [Float], options: [String]) throws -> Message {
    let audio = samples.withUnsafeBytes { Data($0).base64EncodedString() }
    var message = try JSONEncoder().encode(["VoXcribe", "--live", model.rawValue, language, audio] + options)
    message.append(10)
    try input.fileHandleForWriting.write(contentsOf: message)
    while true {
      if let end = pending.firstIndex(of: 10) {
        let packet = pending.prefix(upTo: end)
        pending.removeSubrange(...end)
        guard packet.first == 123, let result = try? JSONDecoder().decode(Message.self, from: packet),
              result.done == true else { continue }
        if let error = result.error { throw Failure(error) }
        return result
      }
      let data = output.fileHandleForReading.availableData
      guard !data.isEmpty,
            pending.count < 1_000_000 else { throw Failure("Процесс распознавания остановлен.") }
      pending.append(data)
    }
  }
}

struct LiveLine: Identifiable, Codable, Equatable {
  let id: UUID
  let track: Int
  let name: String
  let start: Double
  var end: Double
  var text: String
  var draft: Bool
  var words: [Chunk.Word]?
  var mine: Bool { MeetingLabel.isLocal(name) }
}

struct LiveSnapshot {
  var added: [LiveLine] = []
  var drafts: [LiveLine] = []
  var issue: String?
  var lag = 0
}

// Tail the recorder's sparse mono PCM files. Independent file handles keep playback,
// capture and speech analysis off each other's queues. Offsets use the recording clock.
final class LiveSpeech: @unchecked Sendable {
  static let journal = "live.jsonl"
  private final class Lane {
    var offset = 0
    var streamOrigin: Double?
    var samples = [Float]()
    var start = 0.0
    var lastVoice = 0.0
    var decoded = 0
    var draft: LiveLine?
    var id = UUID()
    func clear() {
      samples.removeAll(keepingCapacity: true)
      lastVoice = 0
      decoded = 0
      draft = nil
      id = UUID()
    }
  }
  let folder: URL
  let model: SpeechModel
  private let binary: URL
  private let economy: Bool
  private let language: String
  private let queue = DispatchQueue(label: "vox.live.speech", qos: .utility)
  private var lanes: [Int: Lane] = [:]
  private var worker: LiveWorker?
  private var detector: Silero?
  private var prepared = false
  private var startTime: Double
  private var failure: String?
  private let lock = NSLock()
  private var stopping = false
  private weak var running: LiveWorker?

  init(folder: URL, model: SpeechModel, language: String, start: Double, binary: URL, economy: Bool = false) {
    self.economy = economy
    self.folder = folder
    self.model = model
    self.language = language
    self.startTime = start
    self.binary = binary
  }

  func finishSoon() {
    // A model compilation or a wedged child must not hold up export or quit.
    DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      self.stopping = true
      let child = self.running
      self.lock.unlock()
      child?.stop()
    }
  }

  func read(labels: [Int: String], meeting: Bool, until seconds: Double, flush: Bool,
            partials: Bool, completion: @escaping @MainActor (LiveSnapshot) -> Void) {
    let requested = ProcessInfo.processInfo.systemUptime
    queue.async { [self] in
      var update = LiveSnapshot()
      do {
        if failure == nil {
          if !prepared {
            prepared = true
            if model != .tiny && SpeechModel.vad.installed {
              detector = try? Silero(url: SpeechModel.vad.folder.appendingPathComponent("Silero.mlmodelc"))
            }
          }
          for (id, name) in labels.sorted(by: { $0.key < $1.key }) {
            if meeting && (id < 2 || name == MeetingLabel.backup || MeetingLabel.isMix(name)) { continue }
            let lane = lanes[id] ?? Lane()
            if lanes[id] == nil {
              lane.offset = Int(startTime * 48000)
              lanes[id] = lane
            }
            try process(lane, id: id, name: name, int16: meeting, until: seconds, flush: flush,
                        partials: partials, result: &update)
          }
        }
      } catch {
        failure = error.localizedDescription
        worker = nil
      }
      update.issue = failure
      update.lag = Int(ProcessInfo.processInfo.systemUptime - requested)
      if partials && !flush { update.drafts = lanes.values.compactMap(\.draft) }
      let snapshot = update
      Task { @MainActor in completion(snapshot) }
    }
  }

  private func decode(_ audio: [Float], options: [String] = []) throws -> Message {
    if worker == nil {
      let child = try LiveWorker(model: model, language: language, binary: binary)
      worker = child
      lock.lock()
      running = child
      lock.unlock()
    }
    lock.lock()
    let cancelled = stopping
    lock.unlock()
    guard !cancelled, let worker else { throw Failure("Распознавание не успело за записью.") }
    return try worker.decode(audio, options: options)
  }

  private func process(_ lane: Lane, id: Int, name: String, int16: Bool, until seconds: Double,
                       flush: Bool, partials: Bool, result: inout LiveSnapshot) throws {
    let url = folder.appendingPathComponent("\(id).pcm")
    let width = int16 ? 2 : 4
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let frames = min(Int(try file.seekToEnd()) / width, seconds.isFinite ? Int(seconds * 48000) : Int.max)
    // A participant joining late can have hours of sparse silence before the first packet.
    // Skip the hole without skipping any allocated audio or changing the capture handle.
    if frames - lane.offset > 144000 && lane.draft == nil && lane.lastVoice == 0 {
      let dataStart = lseek(file.fileDescriptor, off_t(lane.offset * width), SEEK_DATA)
      if dataStart > (lane.offset + 24000) * width {
        if lane.streamOrigin != nil {
          try stream([], lane: lane, id: id, name: name, finish: true, result: &result)
        }
        lane.clear()
        lane.offset = min(frames, Int(dataStart) / width)
      }
    }
    // Read at most three seconds per pass, or drain all remaining audio on pause/stop.
    let limit = flush ? frames : min(frames, lane.offset + 144000)
    try file.seek(toOffset: UInt64(lane.offset * width))
    while lane.offset < limit {
      lock.lock()
      let cancelled = stopping
      lock.unlock()
      if cancelled { break }
      let count = min(24000, limit - lane.offset)
      guard count >= 3, let data = try file.read(upToCount: count * width) else { break }
      let length = data.count / width / 3
      guard length > 0 else { break }
      let blockStart = Double(lane.offset) / 48000
      lane.offset += length * 3
      var block = [Float](repeating: 0, count: length)
      data.withUnsafeBytes { raw in
        for i in 0..<length {
          let p = i * 3 * width
          if int16 {
            let a = Int(raw.loadUnaligned(fromByteOffset: p, as: Int16.self))
            let b = Int(raw.loadUnaligned(fromByteOffset: p + 2, as: Int16.self))
            let c = Int(raw.loadUnaligned(fromByteOffset: p + 4, as: Int16.self))
            block[i] = Float(a + b + c) / 98304
          } else {
            let a = raw.loadUnaligned(fromByteOffset: p, as: Float.self)
            let b = raw.loadUnaligned(fromByteOffset: p + 4, as: Float.self)
            let c = raw.loadUnaligned(fromByteOffset: p + 8, as: Float.self)
            block[i] = (a + b + c) / 3
          }
        }
      }
      if model == .tiny {
        if lane.streamOrigin == nil { lane.streamOrigin = blockStart }
        try stream(block, lane: lane, id: id, name: name, finish: false, result: &result)
        continue
      }
      let energy = block.reduce(Float.zero) { $0 + $1 * $1 }
      let audible = energy > Float(length) * 0.00000016
      if lane.samples.isEmpty { lane.start = blockStart }
      lane.samples += block
      let end = Double(lane.offset) / 48000
      if audible {
        let probe = Array(lane.samples.suffix(19200))
        if let detector {
          if let voice = try detector.lastVoice(in: probe) {
            lane.lastVoice = end - Double(probe.count) / 16000 + voice
          }
        } else { lane.lastVoice = end }
      }
      if lane.lastVoice <= lane.start {
        if lane.samples.count > 4800 {
          lane.samples = Array(lane.samples.suffix(4800))
          lane.start = end - 0.3
        }
        continue
      }
      if end - lane.lastVoice >= 0.8 || lane.samples.count >= 192000 {
        try render(lane, id: id, name: name, final: true, result: &result)
      }
    }
    if model == .tiny {
      if flush && lane.streamOrigin != nil {
        try stream([], lane: lane, id: id, name: name, finish: true, result: &result)
      }
      return
    }
    guard lane.lastVoice > lane.start, !lane.samples.isEmpty else {
      if flush { lane.clear() }
      return
    }
    let done = flush || (frames - lane.offset < 3 && seconds - lane.lastVoice >= 0.8)
    let stride = 7200
    if done || (partials && frames - lane.offset < 3 && lane.samples.count - lane.decoded >= stride) {
      try render(lane, id: id, name: name, final: done, result: &result)
    }
  }

  private func render(_ lane: Lane, id: Int, name: String, final: Bool, result: inout LiveSnapshot) throws {
    if lane.decoded != lane.samples.count {
      let text: String
      do { text = try decode(lane.samples).chunk?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
      catch {
        // Preserve the last readable draft if the final decode exceeds the stop deadline.
        guard final, lane.draft != nil else { throw error }
        text = ""
      }
      lane.decoded = lane.samples.count
      if !text.isEmpty {
        lane.draft = LiveLine(id: lane.id, track: id, name: name, start: lane.start,
          end: lane.lastVoice, text: text, draft: true)
      }
    }
    guard final else { return }
    defer { lane.clear() }
    guard var line = lane.draft else { return }
    line.draft = false
    line.end = max(line.start, lane.lastVoice)
    try save(line, result: &result)
  }

  private func stream(_ samples: [Float], lane: Lane, id: Int, name: String,
                      finish: Bool, result: inout LiveSnapshot) throws {
    guard let origin = lane.streamOrigin else { return }
    let response = try decode(samples, options: [String(id), economy ? "eco" : "normal", finish ? "finish" : "push"])
    func shifted(_ chunk: Chunk, draft: Bool) -> LiveLine {
      LiveLine(id: lane.id, track: id, name: name, start: origin + chunk.time,
        end: origin + (chunk.end ?? chunk.time), text: chunk.text, draft: draft,
        words: chunk.words?.map { Chunk.Word(time: origin + $0.time, end: origin + $0.end, text: $0.text) })
    }
    for chunk in response.commits ?? [] {
      try save(shifted(chunk, draft: false), result: &result)
      lane.clear()
    }
    if response.hasDraftUpdate == true { lane.draft = response.chunk.map { shifted($0, draft: true) } }
    if finish {
      lane.streamOrigin = nil
      lane.clear()
    }
  }

  private func save(_ line: LiveLine, result: inout LiveSnapshot) throws {
    result.added.append(line)
    let url = folder.appendingPathComponent(Self.journal)
    var lineData = try JSONEncoder().encode(line)
    lineData.append(10)
    if !FileManager.default.fileExists(atPath: url.path) {
      try lineData.write(to: url, options: .withoutOverwriting)
    } else {
      let file = try FileHandle(forWritingTo: url)
      defer { try? file.close() }
      try file.seekToEnd()
      try file.write(contentsOf: lineData)
    }
  }
}
