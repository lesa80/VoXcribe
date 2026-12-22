import CoreML
import Foundation

/// Silero VAD v6.0. Each overlapping probe is an independent 16 kHz signal.
/// Keep recurrent state within that signal only, never between sources or recordings.
final class Silero {
  private let model: MLModel

  init(url: URL) throws {
    let config = MLModelConfiguration()
    config.computeUnits = .cpuOnly
    model = try MLModel(contentsOf: url, configuration: config)
  }

  private func scan(_ samples: [Float], visit: (Int, Float) -> Void) throws {
    let audio = try MLMultiArray(shape: [1, 576], dataType: .float32)
    let ptr = audio.dataPointer.assumingMemoryBound(to: Float.self)
    func zeroState() throws -> MLMultiArray {
      let state = try MLMultiArray(shape: [1, 128], dataType: .float32)
      memset(state.dataPointer, 0, 128 * MemoryLayout<Float>.stride)
      return state
    }
    var hidden = try zeroState()
    var cell = try zeroState()
    for offset in stride(from: 0, to: samples.count, by: 512) {
      // 64 context samples and a new 32 ms frame. Pad only at signal boundaries.
      let from = max(0, offset - 64)
      let end = min(samples.count, offset + 512)
      memset(audio.dataPointer, 0, 576 * MemoryLayout<Float>.stride)
      samples.withUnsafeBufferPointer { src in
        ptr.advanced(by: offset == 0 ? 64 : 0).update(
          from: src.baseAddress! + from, count: end - from)
      }
      let probability: Float = try autoreleasepool {
        let input = try MLDictionaryFeatureProvider(dictionary: [
          "audio_input": audio, "hidden_state": hidden, "cell_state": cell,
        ])
        let out = try model.prediction(from: input)
        guard let h = out.featureValue(for: "new_hidden_state")?.multiArrayValue,
          let c = out.featureValue(for: "new_cell_state")?.multiArrayValue,
          let score = out.featureValue(for: "vad_output")?.multiArrayValue?[0].floatValue,
          score.isFinite, (0...1).contains(score)
        else { throw Failure("Некорректный ответ Silero VAD.") }
        hidden = h
        cell = c
        return score
      }
      visit(end, probability)
    }
  }

  func lastVoice(in samples: [Float]) throws -> Double? {
    var recent = [Float]()
    var last: Double?
    try scan(samples) { end, probability in
      recent.append(probability)
      if recent.count > 8 { recent.removeFirst() }
      if probability >= 0.55 && recent.filter({ $0 >= 0.55 }).count >= 6
        && recent.contains(where: { $0 >= 0.75 })
      {
        last = Double(end) / 16000
      }
    }
    return last
  }

  // Offline recognition favours recall. Keep short interjections, pad both ends
  // and join nearby phrases. Each range stays in the input sample coordinate system.
  func intervals(_ samples: [Float]) throws -> [Range<Int>] {
    var spans = [Range<Int>]()
    let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
    let gain = min(35, 0.45 / max(peak, 0.00001))
    try scan(gain > 1 ? samples.map { $0 * gain } : samples) { end, score in
      guard score >= 0.25 else { return }
      let start = max(0, end - 512 - 8000)
      let stop = min(samples.count, end + 8000)
      if let prev = spans.last, start <= prev.upperBound + 16000 {
        spans[spans.count - 1] = prev.lowerBound..<stop
      } else { spans.append(start..<stop) }
    }
    return spans
  }
}
