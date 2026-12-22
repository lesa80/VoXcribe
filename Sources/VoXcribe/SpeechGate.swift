import Accelerate
import Foundation

/// A low percentile ignores short peaks. Estimate per microphone, never across devices.
struct MicrophoneFloor {
  private var levels = [Float]()
  private var energy = 0.0
  private var duration = 0.0
  private var estimate: Float = -66
  var decibels: Int? { levels.count >= 5 ? Int(estimate.rounded()) : nil }
  var trigger: Float { pow(10, min(-26, max(-62, estimate + 6)) / 20) }

  mutating func observe(rms: Float, seconds: Double) {
    guard rms.isFinite, seconds > 0 else { return }
    duration += seconds
    energy += Double(rms * rms) * seconds
    guard duration >= 0.08 else { return }
    let level = Float(10 * log10(max(1e-9, energy / duration)))
    energy = 0
    duration = 0
    levels.append(level)
    if levels.count > 100 { levels.removeFirst() }
    guard levels.count >= 5 else { return }
    let sorted = levels.sorted()
    let floor = sorted[sorted.count / 7]
    if levels.count == 5 {
      estimate = floor
    } else {
      estimate += (floor - estimate) * (floor < estimate ? 0.35 : 0.08)
    }
  }
}

struct SpeechPacket: Sendable {
  let id: Int
  let time: Double
  let data: Data
  var duration: Double { Double(data.count) / (4 * 48000) }
  var end: Double { time + duration }
}

struct SpeechProbe: Sendable {
  let token: Int
  let start: Double
  let end: Double
  let activity: [Int: Double]
  let blocks: [SpeechPacket]

  func samples(for id: Int) -> [Float] {
    var result = [Float](repeating: 0, count: Int(((end - start) * 48000).rounded()))
    result.withUnsafeMutableBytes { bytes in
      for block in blocks where block.id == id {
        let offset = Int(((block.time - start) * 48000).rounded()) * 4
        let skip = max(0, -offset)
        let dest = max(0, offset)
        let n = min(bytes.count - dest, block.data.count - skip)
        guard n > 0 else { continue }
        block.data.copyBytes(
          to: bytes.baseAddress!.advanced(by: dest).assumingMemoryBound(to: UInt8.self),
          from: skip..<(skip + n))
      }
    }
    return result
  }
}

/// Inference runs off the recorder queue. Only the presence of speech is retained.
actor SpeechVerifier {
  private let folder: URL
  private var model: GigaAM?
  private var detector: Silero?
  #if MICROPHONE_TEST
    private var useVAD = true
    func setGate(_ on: Bool) { useVAD = on }
  #endif
  init(folder: URL = SpeechModel.giga.folder) {
    self.folder = folder
  }

  // Anti-alias filter before decimating the recorder's 48 kHz mono PCM to 16 kHz.
  private static let kernel: [Float] = {
    let cutoff = 7200.0 / 48000
    let filter = (-24...24).map { i -> Double in
      let x = Double(i) * Double.pi
      let sinc = i == 0 ? 2 * cutoff : sin(2 * cutoff * x) / x
      return sinc * (0.54 + 0.46 * cos(x / 24))
    }
    let total = filter.reduce(0, +)
    return filter.map { Float($0 / total) }
  }()

  static func meaningful(_ text: String) -> Bool {
    let words = text.lowercased().split { !$0.isLetter }
    let ignored: Set<Substring> = [
      "ээ", "эээ", "мм", "ммм", "ага", "угу", "эм", "хм", "ах", "ох", "а", "о", "ну", "ой",
    ]
    let spoken = words.filter { !ignored.contains($0) && Set($0).count > 1 }
    return spoken.contains { $0.count >= 3 || $0 == "да" || $0 == "no" } || spoken.count >= 2
  }

  private func detect(_ pcm: [Float]) throws -> Double? {
    guard pcm.allSatisfy({ $0.isFinite && abs($0) < 1000 }) else {
      throw Failure("Повреждены звуковые данные.")
    }
    guard pcm.count >= 4800 else { return nil }
    var down = [Float](repeating: 0, count: (pcm.count - Self.kernel.count) / 3 + 1)
    let n = down.count
    vDSP_desamp(pcm, 3, Self.kernel, &down, vDSP_Length(n), vDSP_Length(Self.kernel.count))
    // Reject constant tones, steady noise and short impulses before model inference.
    var levels = [Float]()
    for offset in stride(from: 0, through: n - 320, by: 320) {
      var sum: Float = 0
      for i in offset..<(offset + 320) { sum += down[i] * down[i] }
      levels.append(sqrt(sum / 320))
    }
    let active = levels.filter { $0 > 0.00045 }.sorted()
    guard active.count >= 6, active[active.count * 9 / 10] > 1.45 * active[active.count / 8] else {
      return nil
    }
    let peak = down.reduce(Float(0)) { max($0, abs($1)) }
    if peak > 0 && peak < 0.3 {
      var gain = min(35, 0.45 / peak)
      vDSP_vsmul(down, 1, &gain, &down, 1, vDSP_Length(n))
    }
    #if MICROPHONE_TEST
      if !useVAD {
        return try recognize(down) ? Double(n) / 16000 : nil
      }
    #endif
    if detector == nil {
      detector = try Silero(
        url: folder.deletingLastPathComponent().appendingPathComponent("VAD/Silero.mlmodelc"))
    }
    guard let voice = try detector?.lastVoice(in: down) else { return nil }
    return try recognize(down) ? voice : nil
  }
  private func recognize(_ down: [Float]) throws -> Bool {
    if model == nil { model = try GigaAM(folder: folder) }
    guard let model else { throw Failure("Недоступна модель проверки речи.") }
    return try autoreleasepool { Self.meaningful(try model.transcribe(down)) }
  }

  func check(_ probe: SpeechProbe) throws -> Double? {
    for id in probe.activity.keys.sorted(by: { probe.activity[$0]! > probe.activity[$1]! }) {
      if let offset = try detect(probe.samples(for: id)) {
        #if MICROPHONE_TEST
          if !useVAD { return probe.activity[id] }
        #endif
        return min(probe.end, probe.start + offset)
      }
    }
    return nil
  }

  /// Only discard a completed automatic clip after successfully checking its actual tracks.
  func verify(_ folder: URL) async throws -> Bool {
    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent == "0.pcm" || $0.lastPathComponent == "1.pcm" }
    var readAudio = false
    for file in files {
      let input = try FileHandle(forReadingFrom: file)
      defer { try? input.close() }
      let bytes = try input.seekToEnd()
      guard bytes % 4 == 0 else { throw Failure("Повреждён временный звук.") }
      var offset: UInt64 = 0
      while offset < bytes {
        try input.seek(toOffset: offset)
        let length = min(48000 * 4 * 8, Int(bytes - offset))
        guard let data = try input.read(upToCount: length), data.count == length else {
          throw Failure("Не удалось проверить звук записи.")
        }
        readAudio = true
        var samples = [Float](repeating: 0, count: length / 4)
        _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        if try detect(samples) != nil { return true }
        if offset + UInt64(length) == bytes { break }
        offset += UInt64(48000 * 4 * 7)
        await Task.yield()
      }
    }
    guard readAudio else { throw Failure("Нет данных для проверки речи.") }
    return false
  }
}
