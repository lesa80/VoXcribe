import Foundation

enum SettingsMigration {
  static func run(defaults: UserDefaults = .standard,
                  source: String = "app.voxcribe.prototype", target: String = "app.voxcribe.macos") {
    let marker = "didImportPrototypeSettings"
    var current = defaults.persistentDomain(forName: target) ?? [:]
    guard current[marker] == nil else { return }
    if let previous = defaults.persistentDomain(forName: source) {
      current.merge(previous) { saved, _ in saved }
    }
    current[marker] = true
    defaults.setPersistentDomain(current, forName: target)
  }
}
