import SwiftUI

// The owner of the operation holds the clock across navigation and layout changes.
struct ProcessingTime {
  private let start = ContinuousClock.now
  private var end: ContinuousClock.Instant?
  var running: Bool { end == nil }
  var seconds: Double {
    let duration = start.duration(to: end ?? .now).components
    return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
  }
  mutating func finish() { if running { end = .now } }
}

struct ElapsedTime: View {
  let time: ProcessingTime?
  private func label(_ time: ProcessingTime) -> some View {
    let value = durationText(time.seconds)
    let title = time.running ? "Прошло времени" : "Время транскрибации"
    return Label(value, systemImage: "timer")
      .monospacedDigit().fixedSize().help(title).accessibilityLabel(title + " " + value)
  }
  var body: some View {
    if let time {
      if time.running {
        TimelineView(.periodic(from: .now, by: 1)) { _ in label(time) }
      } else {
        label(time)
      }
    }
  }
}

struct ProcessingProgress: View {
  let title: String
  let time: ProcessingTime?
  var body: some View {
    VStack(spacing: 10) {
      ProgressView(title)
      ElapsedTime(time: time).foregroundStyle(.secondary)
    }
  }
}
