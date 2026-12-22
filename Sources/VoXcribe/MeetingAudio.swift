import Foundation

// Serial delivery from ConnectPort. The main actor only changes routing at room boundaries
// and takes a small snapshot for the meters. No AppKit work per audio packet.
final class MeetingAudio {
  struct Routing {
    let site: String
    let legacy: Bool
    let room: String
    let token: String
    let started: Double
    let recorder: Recorder
    let slots: [String: Int]
  }
  private let lock = NSLock()
  private var routing: Routing?
  private var stats = [String: MeetingMeter]()
  private var failure: String?
  private var maxBatch = 0

  func route(_ next: Routing?, reset: Bool = false) {
    lock.withLock {
      if reset {
        stats.removeAll()
        failure = nil
        maxBatch = 0
      }
      if routing?.token != next?.token {
        for id in Array(stats.keys) { stats[id]?.seq = nil }
      }
      routing = next
    }
  }

  func snapshot() -> ([String: MeetingMeter], String?, Int) {
    lock.withLock {
      defer { failure = nil }
      return (stats, failure, maxBatch)
    }
  }

  func consume(_ events: [BrowserEvent]) {
    let now = ProcessInfo.processInfo.systemUptime
    let wall = Date().timeIntervalSince1970
    lock.lock()
    defer { lock.unlock() }
    guard let route = routing, failure == nil else { return }
    maxBatch = max(maxBatch, events.count)
    for e in events {
      guard e.type == "pcm", e.token == route.token, e.meeting == route.room,
        route.legacy ? e.version == "1.0.0" && e.site == nil : e.site == route.site,
        let id = e.id, let slot = route.slots[id], let time = e.time,
        let seq = e.seq, seq >= 0, seq < Int.max - 1,
        let encoded = e.pcm, encoded.utf8.count == 5464, let data = Data(base64Encoded: encoded),
        data.count == 4096
      else { continue }
      let delay = wall - time / 1000
      guard delay >= -0.2, delay < 4, delay <= now - route.started + 0.05 else {
        stats[id, default: MeetingMeter()].late += 1
        continue
      }
      var energy: Float = 0
      data.withUnsafeBytes { bytes in
        for i in 0..<2048 {
          let sample = Float(bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768
          energy += sample * sample
        }
      }
      do {
        try route.recorder.appendMeeting(
          slot, pcm: data,
          at: route.recorder.seconds - delay - (ProcessInfo.processInfo.systemUptime - now))
      } catch {
        failure = error.localizedDescription
        return
      }
      stats[id, default: MeetingMeter()].accept(seq, power: sqrt(energy / 2048), now: now)
      stats[id]?.delayMS = Int(max(0, delay * 1000))
    }
  }
}
