import CoreGraphics

struct WorkspaceLayout: Equatable {
  static let projectInset: CGFloat = 22
  static let pairWidth: CGFloat = 842
  static func voiceWidth(_ width: CGFloat, preferred: CGFloat = 0) -> CGFloat? {
    guard width >= 630 else { return nil }
    return min(width - 424, 350, max(205, preferred > 0 ? preferred : min(280, (width * 0.30).rounded())))
  }
  static func menuWidth(_ width: CGFloat, preferred: CGFloat = 0) -> CGFloat? {
    guard width >= 640 else { return nil }
    return min(width - 424, 330, max(210, preferred > 0 ? preferred : min(270, (width * 0.22).rounded())))
  }
  let sidebar: CGFloat
  let compact: Bool
  init(size: CGSize, compact: Bool) {
    self.compact = compact || size.width < Self.pairWidth
    sidebar = self.compact ? size.width : min(414, max(314, (size.width * 0.30).rounded()))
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
