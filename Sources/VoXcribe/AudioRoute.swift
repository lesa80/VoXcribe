import CoreAudio
import Foundation

struct AudioRoute: Equatable {
  enum Source: String { case microphone, output, meetingOutput }
  let devices: [Device]
  let preferredUID: String
  private let savedName: String

  private static func key(_ source: Source) -> String { "audioDevice." + source.rawValue }

  init(_ source: Source, devices: [Device], defaults: UserDefaults = .standard) {
    self.devices = devices
    // Until explicitly configured, the meeting backup uses the regular output preference.
    let saved =
      defaults.dictionary(forKey: Self.key(source))
      ?? (source == .meetingOutput ? defaults.dictionary(forKey: Self.key(.output)) : nil)
    preferredUID = saved?["uid"] as? String ?? ""
    savedName = saved?["name"] as? String ?? "Устройство"
  }

  static func save(_ device: Device?, for source: Source, defaults: UserDefaults = .standard) {
    // An explicit system choice must survive later changes to the regular output.
    defaults.set(["uid": device?.uid ?? "", "name": device?.name ?? ""], forKey: key(source))
  }

  var systemName: String {
    "Система (\(devices.first(where: \.isDefault)?.name ?? "нет устройства"))"
  }
  var selected: Device? {
    preferredUID.isEmpty
      ? devices.first(where: \.isDefault) : devices.first { $0.uid == preferredUID }
  }
  var title: String {
    if preferredUID.isEmpty { return systemName }
    return selected?.name ?? "Недоступно · \(savedName)"
  }
}

final class DeviceMonitor {
  private let system = AudioObjectID(kAudioObjectSystemObject)
  private let selectors = [
    kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
    kAudioHardwarePropertyDefaultOutputDevice,
  ]
  private let listener: AudioObjectPropertyListenerBlock

  init(_ update: @escaping @MainActor () -> Void) {
    listener = { _, _ in Task { @MainActor in update() } }
    for key in selectors {
      var address = AudioObjectPropertyAddress(
        mSelector: key, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectAddPropertyListenerBlock(system, &address, .main, listener)
    }
  }

  deinit {
    for key in selectors {
      var address = AudioObjectPropertyAddress(
        mSelector: key, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
    }
  }
}
