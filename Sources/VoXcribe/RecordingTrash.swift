import Foundation

/// Only files explicitly linked by VoXcribe may accompany the source to the Trash.
struct RecordingTrash: Identifiable {
  struct File: Identifiable {
    let id: URL
    private let device: NSNumber
    private let inode: NSNumber
    init(_ url: URL) throws {
      let a = try FileManager.default.attributesOfItem(atPath: url.path)
      guard url.isFileURL, a[.type] as? FileAttributeType == .typeRegular,
        let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber
      else { throw Failure("Можно удалить только обычный файл. " + url.lastPathComponent) }
      id = url
      self.device = device
      self.inode = inode
    }
    func validate() throws {
      let current = try File(id)
      guard device == current.device, inode == current.inode else {
        throw Failure("Файл заменён после открытия окна. Повторите выбор.")
      }
    }
  }
  struct Result {
    var removed = [URL]()
    var errors = [String]()
  }
  let id = UUID()
  let sources: [File]
  let artifacts: [File]
  private let owners: [URL: Set<URL>]

  init(_ urls: [URL], history: [String: [String]]) throws {
    sources = try urls.map(File.init)
    let selected = Set(urls.map(\.path))
    var links = [URL: Set<URL>]()
    for (owner, paths) in history {
      for path in paths where !selected.contains(path) {
        links[URL(fileURLWithPath: path), default: []].insert(URL(fileURLWithPath: owner))
      }
    }
    let targets = Set(urls)
    owners = links
    artifacts = links.keys.sorted { $0.path < $1.path }.compactMap {
      guard links[$0]?.isSubset(of: targets) == true,
        $0.pathExtension.lowercased() == "txt" || $0.lastPathComponent.hasSuffix(".transcript.json")
          || $0.lastPathComponent.hasSuffix(".jitsi.json") || $0.lastPathComponent.hasSuffix(".jitsi.mp4")
      else {
        return nil
      }
      return try? File($0)
    }
  }

  func move(
    includeArtifacts: Bool,
    trash: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) async -> Result {
    var result = Result()
    func moveOne(_ file: File) -> Bool {
      do {
        try file.validate()
        try trash(file.id)
        return true
      } catch {
        result.errors.append(file.id.path + " — " + error.localizedDescription)
        return false
      }
    }
    for file in sources where moveOne(file) { result.removed.append(file.id) }
    if includeArtifacts {
      let removed = Set(result.removed)
      for file in artifacts where owners[file.id]?.isSubset(of: removed) == true {
        _ = moveOne(file)
      }
    }
    return result
  }
}
