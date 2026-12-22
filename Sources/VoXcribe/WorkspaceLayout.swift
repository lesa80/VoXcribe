import CoreGraphics

/// Sizes refer to the available window content, excluding the macOS toolbar.
struct WorkspaceLayout: Equatable {
  enum Mode { case compact, pair, stacked, triple }
  static let pairWidth: CGFloat = 842
  let allowsChoice: Bool
  let mode: Mode
  let captureWidth: CGFloat
  let libraryWidth: CGFloat
  var persistentDetail: Bool { mode == .triple || mode == .stacked }

  init(size: CGSize, compact: Bool, stackWhenWide: Bool = false) {
    let w = size.width
    let h = size.height
    allowsChoice = !compact && w >= 1320 && h >= 760
    if compact || w < Self.pairWidth {
      mode = .compact
      captureWidth = w
      libraryWidth = 0
    } else if w >= 1320 && !(allowsChoice && stackWhenWide) {
      mode = .triple
      captureWidth = min(424, max(354, (w * 0.252).rounded()))
      libraryWidth = min(448, max(366, (w * 0.258).rounded()))
    } else if h >= 760 {
      mode = .stacked
      captureWidth = min(444, max(368, (w * 0.388).rounded()))
      libraryWidth = captureWidth
    } else {
      mode = .pair
      captureWidth = max(398, min(446, (w * 426 / 944).rounded()))
      libraryWidth = w - captureWidth
    }
  }
}
