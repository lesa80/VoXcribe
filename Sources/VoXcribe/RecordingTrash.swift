import Foundation

/// Legacy sidecars are recognized only among files explicitly linked to a recording.
enum RecordingAttachment {
  case text, timing, meetingLog, screenLog, meetingVideo, screenVideo, oldDocument, oldMetadata

  init?(_ path: String) {
    let name = (path as NSString).lastPathComponent
    if name.hasSuffix(".artifact.md") || name.hasSuffix(".artifact.txt") { self = .oldDocument }
    else if name.hasSuffix(".artifact.json") { self = .oldMetadata }
    else if name.hasSuffix(".transcript.json") { self = .timing }
    else if name.hasSuffix(".screen.json") { self = .screenLog }
    else if name.hasSuffix(".screen.mp4") { self = .screenVideo }
    else if name.hasSuffix(".jitsi.json") { self = .meetingLog }
    else if name.hasSuffix(".jitsi.mp4") { self = .meetingVideo }
    else if (name as NSString).pathExtension.lowercased() == "txt" { self = .text }
    else { return nil }
  }

  var isMedia: Bool {
    switch self {
    case .meetingLog, .screenLog, .meetingVideo, .screenVideo: true
    default: false
    }
  }
}

/// Only files explicitly linked by VoXcribe may accompany the source to the Trash.
struct RecordingTrash: Identifiable {
  struct File: Identifiable, Equatable {
    let id: URL
    let size: Int
    let modified: Date?
    private let device: NSNumber
    private let inode: NSNumber
    var fileNumber: UInt64 { inode.uint64Value }
    init(_ url: URL) throws {
      let a = try FileManager.default.attributesOfItem(atPath: url.path)
      guard url.isFileURL, a[.type] as? FileAttributeType == .typeRegular,
        let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber
      else { throw Failure("Можно удалить только обычный файл. " + url.lastPathComponent) }
      id = url
      size = (a[.size] as? NSNumber)?.intValue ?? 0
      modified = a[.modificationDate] as? Date
      self.device = device
      self.inode = inode
    }
    func sameFile(as other: Self) -> Bool {
      device == other.device && inode == other.inode
    }

    func sameVersion(as other: Self) -> Bool {
      sameFile(as: other) && size == other.size && modified == other.modified
    }

    func validate() throws {
      guard try File(id) == self else {
        throw Failure("Файл изменён или заменён. Повторите выбор.")
      }
    }
  }
  struct Result {
    var removed = [URL]()
    var errors = [String]()
  }
  let id = UUID()
  let merged: File?
  private let mergedFiles: [File]
  let sources: [File]
  let artifacts: [File]
  private let owners: [URL: Set<URL>]

  init(_ urls: [URL], history: [String: [String]], merged: File? = nil) throws {
    self.merged = merged
    mergedFiles = try (merged.flatMap { history[$0.id.path] } ?? []).map { try File(URL(fileURLWithPath: $0)) }
    sources = try urls.map(File.init)
    let selected = Set(urls.map(\.path))
    guard merged.map({ selected.contains($0.id.path) }) != true else {
      throw Failure("Объединённая запись совпадает с исходником.")
    }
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
        RecordingAttachment($0.path) != nil
      else {
        return nil
      }
      return try? File($0)
    }
  }

  // Shared files appear once, under the first selected owner.
  func groupedArtifacts() -> [URL: [File]] {
    var groups = [URL: [File]]()
    let order = Dictionary(sources.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
    for file in artifacts {
      if let first = owners[file.id]?.compactMap({ order[$0] }).min() {
        groups[sources[first].id, default: []].append(file)
      }
    }
    return groups
  }

  func isShared(_ file: File) -> Bool { (owners[file.id]?.count ?? 0) > 1 }

  func move(
    includeArtifacts: Bool,
    trash: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) async -> Result {
    var result = Result()
    if let merged {
      do {
        try merged.validate()
        for file in mergedFiles { try file.validate() }
        for source in sources { try source.validate() }
      } catch {
        result.errors.append("Объединённая запись или исходники изменились. Файлы сохранены.")
        return result
      }
    }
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
