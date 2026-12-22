import Foundation

/// Display only. Each bar covers one UI interval (50 ms while recording).
struct Waveform {
  static let width = 104
  private static let floor: Float = 0.012
  private var history = [Float](repeating: 0, count: width)
  private var reference = floor
  private(set) var bars = [CGFloat](repeating: 0, count: width)

  mutating func append(_ rms: Float) {
    history.removeFirst()
    history.append(rms.isFinite && rms > 0.0005 ? rms : 0)
    // Ignore isolated transients when estimating a typical loud passage over ~2 seconds.
    let recent = history.suffix(34).sorted()
    let target = max(Self.floor, recent[30], recent[33] * 0.45)
    reference += (target - reference) * (target > reference ? 0.68 : 0.12)
    // Redraw the visible interval with one scale. Leave headroom for louder syllables.
    bars = history.map { value in
      let ratio = value / reference
      if ratio <= 1 { return CGFloat(0.76 * pow(ratio, 0.86)) }
      return CGFloat(0.98 - 0.22 / ratio)
    }
  }

}

/// Tracks advance on the same clock but do not share their level histories.
struct SourceWaveforms {
  private var channels = [Waveform(), Waveform()]
  subscript(_ index: Int) -> Waveform { channels[index] }

  mutating func append(_ rms: [Float]) {
    for i in channels.indices {
      channels[i].append(rms.indices.contains(i) ? rms[i] : 0)
    }
  }

  mutating func clear(_ index: Int) {
    channels[index] = Waveform()
  }
}
