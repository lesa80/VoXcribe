import Foundation

/// Completed normalizations are independent of the current model, library and API key.
struct LanguageDraft: Codable, Identifiable {
  let id: UUID
  let audio: URL
  let origin: LanguageOrigin
  let layout: String
  let proposals: [String]
  var edits = [String:String]()
  var originals = Set<String>()
  var title = "Нормализованная"

  private static func layoutKey(_ plan: LanguagePlan) -> String {
    let rows = plan.groups.map { group in
      group.rows.map { row in
        "\(row.id)|\(row.track ?? -1)|\(row.time ?? -1)|\(row.cues.map(\.end))|\(row.label)"
      }.joined(separator:"\n")
    }
    return LanguageLibrary.digest(Data(rows.joined(separator:"\n\n").utf8))
  }

  init(audio: URL, plan: LanguagePlan) throws {
    try plan.validate()
    guard plan.normalize, !plan.groups.isEmpty, plan.groups.allSatisfy({ !$0.proposal.isEmpty })
      else { throw Failure("Дождитесь завершения обработки.") }
    self.id = UUID()
    self.audio = audio
    origin = plan.origin
    layout = Self.layoutKey(plan)
    proposals = plan.groups.map(\.proposal)
  }

  private static func directory(_ audio: URL, in root: URL) -> URL {
    root.appendingPathComponent("Reviews").appendingPathComponent(LanguageLibrary.digest(Data(audio.path.utf8)))
  }
  func file(in root: URL) -> URL {
    Self.directory(audio,in:root).appendingPathComponent(id.uuidString + ".json")
  }
  func store(in root: URL = LanguageLibrary.folder) throws {
    let path = file(in:root)
    try FileManager.default.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(self).write(to:path,options:.atomic)
  }
  static func list(_ audio: URL, in root: URL = LanguageLibrary.folder) throws -> [Self] {
    let dir = directory(audio,in:root)
    guard FileManager.default.fileExists(atPath:dir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
      .filter { $0.pathExtension == "json" }
      .map { try JSONDecoder().decode(Self.self,from:Data(contentsOf:$0)) }
      .filter { $0.audio == audio }.sorted { $0.origin.date > $1.origin.date }
  }

  func restore(path: URL, labels: [String], duration: Double) throws -> LanguagePlan {
    var plan = try LanguagePlan(path:path,labels:labels,duration:duration,origin:origin)
    guard path.path == origin.source, plan.origin.fingerprint == origin.fingerprint,
      plan.groups.count == proposals.count, Self.layoutKey(plan) == layout else {
      throw Failure("Исходный текст или разметка изменились. Черновик сохранён. Верните исходную версию для сравнения.")
    }
    plan.origin = origin
    for i in plan.groups.indices { plan.groups[i].proposal = proposals[i] }
    return plan
  }

  func text(_ group: LanguageGroup) -> String { edits[group.id] ?? group.proposal }
  func accepting(_ source: LanguagePlan) throws -> LanguagePlan {
    try source.validate()
    guard source.origin.source == origin.source, source.origin.fingerprint == origin.fingerprint,
      source.groups.count == proposals.count, Self.layoutKey(source) == layout else {
      throw Failure("Черновик относится к другой расшифровке.")
    }
    var plan = source
    for i in source.groups.indices {
      let group = source.groups[i]
      let useChange = !originals.contains(group.id)
      let value = text(group).trimmingCharacters(in:.whitespacesAndNewlines)
      if useChange && (value.isEmpty || TranscriptDocument.containsTimestamp(value)) {
        throw Failure("Проверьте текст фрагмента \(group.start.map(clockText) ?? group.id).")
      }
      plan.groups[i].proposal = value
      plan.groups[i].accept = useChange
    }
    return plan
  }
}

extension LanguagePlan {
  // Only an exact request match with every block completed can be opened offline.
  func completed(in folder: URL) throws -> Result? {
    let file = try checkpoint(in:folder)
    guard normalize, FileManager.default.fileExists(atPath:file.path) else { return nil }
    let saved = try JSONDecoder().decode(Checkpoint.self,from:Data(contentsOf:file))
    guard saved.processed == blocks.count, saved.texts.count == groups.count else { return nil }
    try validate()
    var plan = self
    plan.apply(saved)
    plan.origin.date = try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate ?? Date()
    return Result(plan:plan,output:"",checkpoint:file)
  }
}
