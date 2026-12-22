import AppKit
import CoreAudio

@MainActor final class AppFilter: ObservableObject {
  private let defaults: UserDefaults
  @Published var restricted: Bool {
    didSet { defaults.set(restricted, forKey: "autoRestricted") }
  }
  @Published private(set) var selected: [String: String] {
    didSet { defaults.set(selected, forKey: "autoApplications") }
  }
  @Published var locked = false
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    restricted = defaults.bool(forKey: "autoRestricted")
    selected = defaults.dictionary(forKey: "autoApplications") as? [String: String] ?? [:]
  }
  var ids: [String]? { restricted ? selected.keys.sorted() : nil }
  func add(_ id: String, name: String) {
    guard !locked, !id.isEmpty else { return }
    selected[id] = name
  }
  func remove(_ id: String) { if !locked { selected[id] = nil } }
}

enum SystemTap {
  static func description(uid: String, apps: [String]?) throws -> CATapDescription {
    guard let apps else {
      return CATapDescription(excludingProcesses: [], deviceUID: uid, stream: 0)
    }
    guard !apps.isEmpty else {
      throw Failure("Добавьте приложения в настройках автозаписи или отключите системный звук.")
    }
    // Inclusive taps only. A missing app must never widen capture to the whole output.
    if #available(macOS 26, *) {
      let tap = CATapDescription(processes: [], deviceUID: uid, stream: 0)
      tap.isExclusive = false
      tap.bundleIDs = apps
      tap.isProcessRestoreEnabled = true
      return tap
    }
    let system = AudioObjectID(kAudioObjectSystemObject)
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var bytes: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == noErr, bytes > 0
    else {
      throw Failure("Не удалось получить список аудиопроцессов.")
    }
    var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / 4)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, &ids) == noErr else {
      throw Failure("Не удалось прочитать список аудиопроцессов.")
    }
    let active = ids.filter {
      apps.contains(Device.property($0, kAudioProcessPropertyBundleID, "" as CFString) as String)
    }
    guard !active.isEmpty else {
      throw Failure("Запустите выбранное приложение со звуком и включите автозапись ещё раз.")
    }
    return CATapDescription(processes: active, deviceUID: uid, stream: 0)
  }
}
