import SwiftUI
import AVFoundation

// Keep frequent player ticks out of the transcript view hierarchy.
@MainActor final class TranscriptFocus: ObservableObject {
  @Published private(set) var hits = [TranscriptDocument.Hit]()
  @Published var following = true
  @Published var jump = 0
  var visible = Set<Int>()
  func suspend() { if following { following = false } }
  @Published private var requested: TranscriptDocument.Voice.Turn?
  // Preserve overlapping cues for the text editor, but give chat and tracks
  // one shared destination. The first hit is the most recently started cue.
  @Published private(set) var selectedRow: Int?
  var chatRow: Int? { selectedRow ?? requested?.row ?? hits.first?.row }
  var chatHit: TranscriptDocument.Hit? { hits.first { $0.row == chatRow } }

  func select(row: Int) {
    requested = nil
    selectedRow = row
  }

  func follow(turn: TranscriptDocument.Voice.Turn? = nil) {
    selectedRow = nil
    requested = turn
    following = true
    jump += 1
  }

  func update(_ next: [TranscriptDocument.Hit], at time: Double?) {
    if let turn = requested {
      // A second voice or a short pause inside a merged message must not steal a manual jump.
      let inside = time.map { $0 >= turn.start - 0.0005 && ($0 < turn.end || $0 == turn.start) } ?? false
      if !inside { requested = nil }
    }
    // A click without seeking survives word ticks within the current phrase.
    if selectedRow != nil && next.first?.row != hits.first?.row { selectedRow = nil }
    if next != hits { hits = next }
  }

  func clearSelection() {
    selectedRow = nil
    requested = nil
  }
}

@MainActor final class TranscriptPlayhead: ObservableObject {
  let focus = TranscriptFocus()
  @Published private(set) var seconds = 0.0
  @Published var drag: Double?
  @Published var speed: Float = 1
  private var target: URL?
  private var playingURL: URL?
  private var doc: TranscriptDocument?
  func bind(_ document: TranscriptDocument?, to url: URL?) {
    if target != url { focus.following = true; drag = nil; focus.visible = [] }
    if doc?.id != document?.id { focus.clearSelection() }
    target = url
    doc = document
    update()
  }
  func hasPosition(_ url: URL) -> Bool { playingURL == url }
  func position(_ url: URL) -> Double { playingURL == url ? seconds : 0 }
  func move(to time: Double, url: URL?) {
    playingURL = url
    seconds = time
    update()
  }
  private func update() {
    let next = playingURL == target && target != nil ? doc?.active(at: seconds) ?? [] : []
    focus.update(next, at: playingURL == target ? seconds : nil)
  }
}

struct FollowButton: View {
  @ObservedObject var focus: TranscriptFocus
  var body: some View {
    if !focus.following && !focus.hits.isEmpty {
      Button { focus.follow() } label: {
        Label("К текущей фразе", systemImage: "scope")
      }.actionStyle(.accentColor).padding(.bottom, 8)
    }
  }
}
