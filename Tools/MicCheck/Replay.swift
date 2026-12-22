import Foundation

struct Frame: Sendable {
  let data: Data
  let time: Double
  let rms: Float
}
actor Replay {
  func results(_ frames: [Frame]) async throws -> [String] {
    var lines = [String]()
    var baseline = [String: String]()
    for vad in [false, true] {
      let verifier = SpeechVerifier()
      await verifier.setGate(vad)
      for (stage, start, end) in [
        ("Фон", 0.0, 12.0), ("Тихая речь", 12, 24), ("Пауза", 25, 59.9), ("Обычная речь", 60, 72),
      ] {
        try Task.checkCancellation()
        let root = Recorder.recovery
        let auto = AutoSegments(root: root, directory: root, verifier: verifier)
        var tick = 0.0
        var first: Double?
        var batch = [AudioClip]()
        for frame in frames where frame.time >= start && frame.time < end {
          let t = frame.time - start
          try auto.receive(id: 0, data: frame.data, time: t, rms: frame.rms)
          if t < tick { continue }
          tick = t + 0.06
          if let p = auto.nextProbe(at: t) {
            try Task.checkCancellation()
            let when = try await verifier.check(p)
            try auto.complete(p, speechAt: when)
          }
          try auto.advance(to: t)
          let status = auto.status(at: t)
          if first == nil && status.duration != nil { first = t }
          batch += status.finished
        }
        try auto.finish(at: end - start)
        batch += auto.status(at: end - start).finished
        var passed = 0
        for c in batch { if try await verifier.verify(c.folder) { passed += 1 } }
        let time = first.map { String(format: "%.1f с", $0) } ?? "нет запуска"
        let info =
          stage + " · " + time + (first == nil ? "" : (passed > 0 ? " · принято" : " · отклонено"))
        print((vad ? "VAD " : "OLD ") + info)
        fflush(stdout)
        let brief = first == nil ? "—" : time + (passed > 0 ? " ✓" : " ×")
        if vad {
          lines.append(stage + "    " + (baseline[stage] ?? "—") + "   →   " + brief)
        } else {
          baseline[stage] = brief
        }
      }
    }
    return lines
  }
}
