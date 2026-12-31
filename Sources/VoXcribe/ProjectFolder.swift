import AVFoundation
import Foundation

/// Portable catalogue. URL is only a runtime handle. Children are addressed relative to the folder.
struct ProjectManifest: Codable {
  struct AudioTrack: Codable {
    let id: Int
    let label: String
  }
  struct Version: Codable {
    let id: UUID
    var file: String
    var paired: Bool
    var date: Date
    var parent: UUID?
    var name: String?
    var engine: String?
    var count: Int?
  }
  var schema = 1
  var id: UUID
  var title: String
  let startedAt: Date
  let sourceName: String
  let primary: String
  let media: [String]
  let duration: Double
  let tracks: [AudioTrack]
  let embeddedVideos: Int
  // External video intervals, offsets and participant IDs live in the original relative video journal.
  var versions = [Version]()
  var pinned: UUID?
  var current: UUID?
  var personal = Set<Int>()
  var customTitle: String?
  var useCustomTitle: Bool?
  var migratedFrom: String?
  var renamePending: Bool?
  var createdAt: Date? = Date()
  var timeZone: String? = TimeZone.current.identifier
}

struct ProjectFolder {
  let root: URL
  var info: ProjectManifest
  var audio: URL { root.appendingPathComponent(info.primary) }
  var manifest: URL { root.appendingPathComponent("project.json") }
  var files: [URL] {
    var paths = info.media.filter { $0 != info.primary }.map { root.appendingPathComponent($0) }
    for v in info.versions {
      let url = root.appendingPathComponent(v.file)
      if v.paired { paths.append(TranscriptArchive.sidecar(url)) }
      paths.append(url)
    }
    return paths
  }
  func version(_ id: UUID?) -> URL? {
    info.versions.first { $0.id == id }.map { root.appendingPathComponent($0.file) }
  }
  func versionID(_ file: URL?) -> UUID? {
    guard let file else { return nil }
    return info.versions.first { root.appendingPathComponent($0.file).path == file.path }?.id
  }
  static func root(for audio: URL) -> URL? {
    let dir = audio.deletingLastPathComponent()
    guard dir.lastPathComponent == "Media" else { return nil }
    let root = dir.deletingLastPathComponent()
    return FileManager.default.fileExists(atPath: root.appendingPathComponent("project.json").path) ? root : nil
  }
  static func find(_ audio: URL) -> Self? {
    guard let root = root(for: audio), let project = try? open(root), project.audio.path == audio.path else { return nil }
    return project
  }

  static func open(_ root: URL) throws -> Self {
    let url = root.appendingPathComponent("project.json")
    guard root.isFileURL, root.path != "/", try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
      try RecordingTrash.File(url).size <= 16_777_216 else { throw Failure("Проверьте папку проекта.") }
    let info = try JSONDecoder().decode(ProjectManifest.self, from: Data(contentsOf: url))
    guard info.schema == 1 else { throw Failure("Эта версия проекта не поддерживается. Обновите VoXcribe.") }
    let project = Self(root: root, info: info)
    try project.validate()
    return project
  }
  private func validate() throws {
    guard !info.title.isEmpty, info.title.count <= 512, Set(info.media).count == info.media.count,
      info.media.contains(info.primary), info.duration.isFinite, info.duration >= 0,
      Set(info.versions.map(\.id)).count == info.versions.count,
      Set(info.versions.map(\.file)).count == info.versions.count else { throw Failure("Повреждена опись проекта.") }
    for (dir, names) in [("Media",info.media), ("Transcripts",info.versions.map(\.file))] {
      for path in names {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "..", name != ".", !name.contains("\0"),
              path == dir + "/" + name, dir != "Transcripts" || name.hasSuffix(".txt") else {
          throw Failure("Недопустимый путь в проекте.")
        }
      }
    }
    for dir in ["Media", "Transcripts", "Edit", "Exports"] {
      try checkDirectory(dir)
    }
    for file in files + [audio] {
      if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
        throw Failure("Вместо файла проекта обнаружена ссылка.")
      }
    }
    _ = try RecordingTrash.File(audio)
  }

  private func checkDirectory(_ name: String) throws {
    let url = root.appendingPathComponent(name)
    if let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
       attr[.type] as? FileAttributeType != .typeDirectory { throw Failure("Проверьте папку «\(name)».") }
  }
  func directory(_ name: String) throws -> URL {
    guard ["Transcripts", "Edit", "Exports"].contains(name) else { throw Failure("Неизвестная папка.") }
    try checkDirectory(name)
    let url = root.appendingPathComponent(name, isDirectory: true)
    if !FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
    return url
  }
  func write() throws {
    try validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(info).write(to: manifest, options: .atomic)
  }
  static func split(_ name: String) -> (Date?, String) {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.dateFormat = "yyyy-MM-dd HH-mm-ss"
    let prefix = String(name.prefix(19))
    if name.dropFirst(19).first == " ", let date = fmt.date(from: prefix), fmt.string(from: date) == prefix {
      return (date, String(name.dropFirst(20)))
    }
    return (nil, name)
  }
  static func singleLineTitle(_ title: String) -> String {
    // Leave spaces intact during normal typing. Only normalize multiline input.
    guard title.contains(where: \.isNewline) else { return title }
    let lines = title.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if let first = lines.first, lines.allSatisfy({ $0 == first }) { return first }
    return lines.joined(separator: " ")
  }
  static func clean(_ title: String) throws -> String {
    let value = singleLineTitle(title).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains("\0"), value.count <= 512 else {
      throw Failure("Введите название от 1 до 512 символов.")
    }
    return value
  }
  func destination() throws -> URL {
    let safe = info.title.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
    var base = Export.Destination.filename(info.startedAt, safe)
    while base.utf8.count > 210 { base.removeLast() }
    for i in 1...9999 {
      let folder = root.deletingLastPathComponent().appendingPathComponent(i == 1 ? base : base + " (\(i))", isDirectory: true)
      if folder.path == root.path || !FileManager.default.fileExists(atPath: folder.path)
        || (folder.path.lowercased() == root.path.lowercased()
            && (try? folder.resourceValues(forKeys:[.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == false) { return folder }
    }
    throw Failure("Не удалось подобрать имя папки.")
  }
  mutating func register(_ url: URL, paired: Bool, archive: TranscriptArchive? = nil, id: UUID = UUID(), parent: UUID? = nil) throws {
    guard url.deletingLastPathComponent().path == root.appendingPathComponent("Transcripts").path else {
      throw Failure("Версия должна находиться в папке проекта.")
    }
    if let index = info.versions.firstIndex(where: { $0.file == "Transcripts/" + url.lastPathComponent }) {
      let existing = info.versions.remove(at:index)
      info.versions.append(existing)
    } else {
      let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
      info.versions.append(.init(id: id, file: "Transcripts/" + url.lastPathComponent, paired: paired,
        date: date, parent: parent, name: archive?.versionName, engine: archive?.engine,
        count: archive.map { $0.aligned?.count ?? $0.segments.count }))
    }
  }
}

/// A new project is made visible by one rename on the destination volume.
final class ProjectStage {
  let root: URL
  let media: URL
  let id: UUID
  private var published = false
  init(in parent: URL, id: UUID = UUID()) throws {
    try RecordingFolder.prepare(parent)
    var cursor = parent.resolvingSymlinksInPath().standardizedFileURL
    while cursor.path != "/" && !cursor.path.isEmpty {
      if FileManager.default.fileExists(atPath:cursor.appendingPathComponent("project.json").path),
         (try? ProjectFolder.open(cursor)) != nil { throw Failure("Выберите папку вне другого проекта.") }
      cursor.deleteLastPathComponent()
    }
    self.id = id
    root = parent.appendingPathComponent(".vox-project-" + UUID().uuidString, isDirectory: true)
    media = root.appendingPathComponent("Media", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: false)
  }
  deinit {
    if !published { try? FileManager.default.removeItem(at: root) }
  }
  func describe(_ audio: URL, name: String? = nil, date: Date? = nil) async throws -> ProjectFolder {
    guard audio.deletingLastPathComponent().path == media.path else { throw Failure("Файл сохранён вне проекта.") }
    let item = try await Media(audio)
    let (start, title) = ProjectFolder.split(audio.deletingPathExtension().lastPathComponent)
    let assets = try FileManager.default.contentsOfDirectory(atPath: media.path).sorted()
    let videos = try await item.asset.loadTracks(withMediaType: .video)
    return ProjectFolder(root: root, info: .init(id: id, title: try ProjectFolder.clean(title.isEmpty ? "Запись" : title),
      startedAt: date ?? start ?? Date(), sourceName: name ?? audio.lastPathComponent,
      primary: "Media/" + audio.lastPathComponent, media: assets.map { "Media/" + $0 }, duration: item.duration,
      tracks: item.tracks.map { .init(id: $0.id, label: item.label(for: $0)) }, embeddedVideos: videos.count))
  }
  func publish(_ project: ProjectFolder) throws -> ProjectFolder {
    guard project.root == root, project.info.id == id, !published else { throw Failure("Проект уже сохранён.") }
    try project.write()
    let final = try project.destination()
    try FileManager.default.moveItem(at: root, to: final)
    published = true
    return ProjectFolder(root: final, info: project.info)
  }
}
