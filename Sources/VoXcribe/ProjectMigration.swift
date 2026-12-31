import Foundation
import CryptoKit

/// Read-only inventory. No source is moved or unlinked during migration.
struct ProjectMigration: Identifiable {
  var id: URL { source.id }
  let source: RecordingTrash.File
  let assets: [RecordingTrash.File]
  let versions: [RecordingTrash.File]
  let documents: [URL]
  let documentBytes: Int64
  let personal: Set<Int>
  let pinned: URL?
  let title: MovieTitleOverride
  let date: Date
  var bytes: Int64 { ([source] + assets + versions).reduce(0) { $0 + Int64($1.size) } }
  var key: String {
    let values = ([source] + assets.sorted { $0.id.path < $1.id.path } + versions).map { "\($0.id.path)|\($0.fileNumber)|\($0.size)|\($0.modified?.timeIntervalSince1970 ?? 0)" }
    return SHA256.hash(data: Data(values.joined(separator:"\n").utf8)).map { String(format:"%02x",$0) }.joined()
  }

  init(file: URL, date: Date, links: [URL], personal: [String:UInt64], pin: String?, defaults: UserDefaults) throws {
    let stamp = try RecordingTrash.File(file)
    self.source = stamp
    self.date = ProjectFolder.split(file.deletingPathExtension().lastPathComponent).0 ?? date
    self.personal = Set(personal.compactMap { $0.value == stamp.fileNumber ? Int($0.key) : nil })
    pinned = pin.map { URL(fileURLWithPath:$0) }
    title = .load(for: stamp, original: "", from: defaults)
    documents = links.filter { RecordingAttachment($0.path) == .oldDocument }
    documentBytes = documents.reduce(0) { $0 + Int64((try? RecordingTrash.File($1).size) ?? 0) }
    let texts = links.filter { RecordingAttachment($0.path) == .text }
    var paired = [URL]()
    for path in texts {
      paired.append(path)
      let json = TranscriptArchive.sidecar(path)
      if links.contains(json) || FileManager.default.fileExists(atPath: json.path) { paired.append(json) }
    }
    if links.contains(where: { RecordingAttachment($0.path) == .timing && !paired.contains($0) }) {
      throw Failure("Нет текста для одной из версий. Проверьте файлы расшифровки.")
    }
    versions = try paired.map(RecordingTrash.File.init)
    var paths = links.filter { RecordingAttachment($0.path)?.isMedia == true }
    let journal = Export.videoJournal(for: file)
    if file.pathExtension.lowercased() == "m4a", FileManager.default.fileExists(atPath: journal.path) {
      if !paths.contains(journal) { paths.append(journal) }
      for clip in try VideoJournal.read(file).journal.videoClips ?? [] {
        let child = try clip.file(for: file)
        if !paths.contains(child) { paths.append(child) }
      }
    }
    assets = try paths.map(RecordingTrash.File.init)
  }

  private func checksum(_ url: URL) throws -> SHA256.Digest {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let data = try handle.read(upToCount: 2_097_152), !data.isEmpty {
      try Task.checkCancellation()
      hash.update(data:data)
    }
    return hash.finalize()
  }

  func migrate(to parent: URL) async throws -> ProjectFolder {
    let fm = FileManager.default
    try RecordingFolder.prepare(parent)
    try Export.checkSpace(parent, bytes: bytes)
    let stage = try ProjectStage(in: parent)
    let media = [source] + assets
    for input in media {
      try Task.checkCancellation()
      try input.validate()
      let output = stage.media.appendingPathComponent(input.id.lastPathComponent)
      try fm.copyItem(at: input.id, to: output)
      guard try checksum(input.id) == checksum(output) else { throw Failure("Копия повреждена.") }
      try input.validate()
    }
    let audio = stage.media.appendingPathComponent(source.id.lastPathComponent)
    var project = try await stage.describe(audio, date: date)
    let original = try await Media(source.id)
    guard abs(original.duration - project.info.duration) < 0.01,
      original.tracks.map(\.id) == project.info.tracks.map(\.id) else { throw Failure("Изменились дорожки.") }
    if fm.fileExists(atPath: Export.videoJournal(for: audio).path) {
      for entry in try VideoJournal.read(audio).journal.videoClips ?? [] {
        _ = try await entry.open(entry.file(for: audio),duration:project.info.duration)
      }
    }
    project.info.migratedFrom = key
    project.info.personal = personal
    if !title.text.isEmpty {
      project.info.customTitle = title.text
      project.info.useCustomTitle = title.enabled
    }
    let texts = versions.filter { $0.id.pathExtension.lowercased() == "txt" }
    var ids = [String:UUID]()
    for path in texts { ids[path.id.path] = UUID() }
    for input in texts {
      try Task.checkCancellation()
      try input.validate()
      guard let uuid = ids[input.id.path] else { continue }
      let url = try project.directory("Transcripts").appendingPathComponent(uuid.uuidString + ".txt")
      let json = TranscriptArchive.sidecar(input.id)
      let paired = versions.contains { $0.id.path == json.path }
      var archive: TranscriptArchive?
      var base: UUID?
      if paired {
        _ = try String(contentsOf:input.id,encoding:.utf8)
        var item = try JSONDecoder().decode(TranscriptArchive.self, from: Data(contentsOf:json))
        guard item.version == 1, abs(item.duration - project.info.duration) < 0.1,
          item.segments.allSatisfy({ $0.time >= 0 && $0.time <= project.info.duration + 1 }),
          item.segments.isEmpty || Chunk.render(item.segments).utf8.elementsEqual(item.original.utf8) else {
          throw Failure("Разметка не совпадает с записью. " + json.lastPathComponent)
        }
        base = item.parentFile.flatMap { ids[$0] }
        item.parentFile = base?.uuidString
        try JSONEncoder().encode(item).write(to: TranscriptArchive.sidecar(url), options: .withoutOverwriting)
        archive = item
      }
      try fm.copyItem(at: input.id, to: url)
      guard try checksum(input.id) == checksum(url) else { throw Failure("Не удалось проверить текст.") }
      try project.register(url, paired:paired, archive:archive, id:uuid, parent:base)
      project.info.versions[project.info.versions.count-1].date =
        (try? input.id.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? date
    }
    project.info.pinned = pinned.flatMap { ids[$0.path] }
    for stamp in media + versions { try stamp.validate() }
    try Task.checkCancellation()
    return try stage.publish(project)
  }
}


extension ProjectMigration {
  func run(in parent: URL, archive: Bool) async throws -> ProjectFolder {
    let fm = FileManager.default
    try RecordingFolder.prepare(parent)
    for stamp in [source] + assets + versions { try stamp.validate() }
    if archive { try Export.checkSpace(parent,bytes:documentBytes) }
    let signature = key
    if archive && !documents.isEmpty {
      var destination = parent
      for name in ["Архив документов", String(signature.prefix(20))] {
        destination.appendPathComponent(name,isDirectory:true)
        if !fm.fileExists(atPath:destination.path) {
          try fm.createDirectory(at:destination,withIntermediateDirectories:false)
        }
        guard try fm.attributesOfItem(atPath:destination.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw Failure("Проверьте папку архива.") }
      }
      for path in documents {
        let stamp = try RecordingTrash.File(path)
        let target = destination.appendingPathComponent(path.lastPathComponent)
        if !fm.fileExists(atPath:target.path) { try fm.copyItem(at:path,to:target) }
        _ = try RecordingTrash.File(target)
        guard try checksum(path) == checksum(target) else { throw Failure("Копия документа отличается от оригинала.") }
        try stamp.validate()
      }
    }
    for dir in try fm.contentsOfDirectory(at:parent,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
      try Task.checkCancellation()
      if let existing = try? ProjectFolder.open(dir), existing.info.migratedFrom == signature {
        for file in existing.files { _ = try RecordingTrash.File(file) }
        for input in [source] + assets {
          let target = existing.audio.deletingLastPathComponent().appendingPathComponent(input.id.lastPathComponent)
          guard try checksum(input.id) == checksum(target) else { throw Failure("Сохранённая копия изменилась. Проверьте папку проекта.") }
        }
        return existing
      }
    }
    return try await migrate(to:parent)
  }
}
