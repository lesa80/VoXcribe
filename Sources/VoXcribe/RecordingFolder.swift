import Combine
import Foundation

@MainActor final class RecordingFolder: ObservableObject {
  nonisolated static let standard = URL.musicDirectory.appending(
    path: "VoXcribe", directoryHint: .isDirectory)
  private let defaults: UserDefaults
  private let key = "recordingFolderPath"
  @Published private(set) var url: URL
  var isDefault: Bool { url.path == Self.standard.path }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let path = defaults.string(forKey: key), path.hasPrefix("/") {
      url = URL(fileURLWithPath: path, isDirectory: true)
    } else {
      url = Self.standard
    }
  }

  func select(_ folder: URL) throws {
    guard folder.isFileURL else { throw Failure("Выберите папку в Finder.") }
    try Self.validate(folder)
    if folder.path == Self.standard.path {
      reset()
      return
    }
    defaults.set(folder.path, forKey: key)
    url = folder
  }

  func reset() {
    defaults.removeObject(forKey: key)
    url = Self.standard
  }

  nonisolated private static func validate(_ folder: URL) throws {
    var isFolder: ObjCBool = false
    let fm = FileManager.default
    guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
      fm.isWritableFile(atPath: folder.path)
    else {
      throw Failure(
        "Папка «\(folder.lastPathComponent)» недоступна для записи. Проверьте доступ или выберите другую папку."
      )
    }
  }

  nonisolated static func prepare(_ folder: URL) throws {
    // Never silently recreate a missing custom folder, e.g. on a disconnected volume.
    if folder.path == standard.path {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try validate(folder)
  }
}
