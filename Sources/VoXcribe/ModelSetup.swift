import Foundation

struct ModelSetup {
  static let order: [SpeechModel] = [.giga, .vad, .turbo, .large]
  private(set) var selection: Set<SpeechModel> = [.giga, .vad]

  let fromSettings: Bool
  init(installed: Set<SpeechModel> = [], fromSettings: Bool = false) {
    self.fromSettings = fromSettings
    if !installed.isEmpty { selection = installed }
  }

  // Only the desktop launch should consume the offer, never a recognition worker.
  static func firstLaunch(hasModels: Bool, defaults: UserDefaults = .standard) -> Self? {
    let key = "didOfferModelSetup"
    guard !defaults.bool(forKey: key) else { return nil }
    defaults.set(true, forKey: key)
    return hasModels ? nil : Self()
  }

  mutating func set(_ model: SpeechModel, enabled: Bool) {
    if enabled {
      selection.insert(model)
      if model == .vad { selection.insert(.giga) }
    } else {
      selection.remove(model)
      if model == .giga { selection.remove(.vad) }
    }
  }

  func pending(excluding installed: Set<SpeechModel>) -> [SpeechModel] {
    Self.order.filter { selection.contains($0) && !installed.contains($0) }
  }
}
