import Foundation

enum VideoSource: String, CaseIterable, Codable {
  case tab, screen, speaker, cameras, mine
  var title: String {
    switch self {
    case .tab: "Вся вкладка конференции"
    case .screen: "Демонстрация экрана"
    case .speaker: "Активный выступающий"
    case .cameras: "Камеры участников"
    case .mine: "Моя камера"
    }
  }
}

struct VideoClip: Codable {
  let suffix: String
  let source: VideoSource
  let participant: String?
  let audioSeconds: Double
  let width: Int
  let height: Int
}
