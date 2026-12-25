import CoreGraphics

struct WorkspaceLayout: Equatable {
  // The available size is the workspace content, excluding the title bar.
  static func dialogSize(in size: CGSize, minimumWidth: CGFloat, preferredHeight: CGFloat? = nil) -> CGSize {
    let width = min(max(1, size.width - 24), max(minimumWidth, floor(size.width * 2 / 3)))
    let height = max(1, floor(size.height * 0.9))
    return CGSize(width: width, height: min(height, preferredHeight ?? height))
  }

  static let projectInset: CGFloat = 22
  static let pairWidth: CGFloat = 842
  static func structureBounds(_ width: CGFloat) -> ClosedRange<CGFloat> {
    205...max(205, min(width - 424, 520))
  }
  static func menuBounds(_ width: CGFloat) -> ClosedRange<CGFloat> {
    210...max(210, min(width - 424, 520))
  }
  static func voiceWidth(_ width: CGFloat, preferred: CGFloat = 0) -> CGFloat? {
    guard width >= 630 else { return nil }
    return structureBounds(width).fit(preferred, fallback: min(280, (width * 0.30).rounded()))
  }
  static func menuWidth(_ width: CGFloat, preferred: CGFloat = 0) -> CGFloat? {
    guard width >= 640 else { return nil }
    return menuBounds(width).fit(preferred, fallback: min(270, (width * 0.22).rounded()))
  }
  let sidebar: CGFloat
  let sidebarBounds: ClosedRange<CGFloat>
  let compact: Bool
  init(size: CGSize, compact: Bool, preferred: CGFloat = 0) {
    self.compact = compact || size.width < Self.pairWidth
    sidebarBounds = 314...max(314, min(620, size.width - 528))
    sidebar = self.compact ? size.width :
      sidebarBounds.fit(preferred, fallback: min(414, (size.width * 0.30).rounded()))
  }
}

extension ClosedRange where Bound == CGFloat {
  func fit(_ preferred: CGFloat, fallback: CGFloat) -> CGFloat {
    let value = preferred > 0 && preferred.isFinite ? preferred : fallback
    return Swift.min(upperBound, Swift.max(lowerBound, value))
  }
}

enum ProjectSection: String, CaseIterable, Identifiable {
  case chat = "Транскрипция", audio = "Аудио", video = "Видео"
  case transcript = "Оригинальная", normalized = "Нормализованная", documents = "Документы"
  static func resolve(_ selected: Self?, in available: [Self]) -> Self {
    if let selected, available.contains(selected) { return selected }
    return available.contains(.chat) ? .chat : .audio
  }

  var id: Self { self }
  var symbol: String {
    switch self {
    case .chat: "bubble.left.and.bubble.right"
    case .audio: "waveform"
    case .video: "video"
    case .transcript: "text.bubble"
    case .normalized: "sparkles"
    case .documents: "doc.on.doc"
    }
  }
}
