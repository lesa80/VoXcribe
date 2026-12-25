import Foundation
import CryptoKit

struct LanguagePrompt: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var body: String
  var normalize = false
  var markdown = true
  var dictionaries = Set<UUID>()
  var builtIn = false
  var revision = 1
  var archived = false
}

struct LanguageTerm: Codable, Hashable {
  var spelling: String
  var variants: String
  var note: String
  var forms: [String] {
    ([spelling] + variants.components(separatedBy: "|")).map {
      $0.trimmingCharacters(in: .whitespaces).lowercased()
    }.filter { !$0.isEmpty }
  }
  var row: String { [spelling, variants, note].joined(separator: ";") }
}

struct LanguageDictionary: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var revision = 1
  var normal = false
  var entries: [LanguageTerm]
  var csv: String { entries.map(\.row).joined(separator: "\n") }

  // Keep the source IDs and order for receipts. The first dictionary has priority.
  static func merged(_ sources: [Self]) -> [Self] {
    guard sources.count > 1 else { return sources }
    struct Entry {
      let source: Int
      let spelling: String
      var variants = Set<String>()
      var notes = [String]()
    }
    var entries = [Entry]()
    var byName = [String: Int]()
    var rows = [(owner: Int, variants: [String])]()

    for (source, dictionary) in sources.enumerated() {
      for term in dictionary.entries {
        let key = term.spelling.lowercased()
        let variants = term.variants.split(separator: "|").map {
          $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        // A shared pronunciation alone doesn't make two different terms synonyms.
        // Collapse reciprocal aliases such as workflow ↔ воркфлоу.
        let owner: Int
        if let existing = byName[key] {
          owner = existing
        } else if let reciprocal = variants.compactMap({ byName[$0.lowercased()] }).filter({
          entries[$0].source != source && entries[$0].variants.contains(key)
        }).min() {
          owner = reciprocal
        } else {
          owner = entries.count
          entries.append(Entry(source: source, spelling: term.spelling))
        }
        byName[key] = owner
        entries[owner].variants.formUnion(variants.map { $0.lowercased() })
        if !term.note.isEmpty && !entries[owner].notes.contains(term.note) {
          entries[owner].notes.append(term.note)
        }
        rows.append((owner, variants))
      }
    }

    // Reserve all canonical spellings before assigning aliases in source order.
    var claimed = Set(entries.map { $0.spelling.lowercased() })
    var aliases = Array(repeating: [String](), count: entries.count)
    for row in rows {
      for variant in row.variants where claimed.insert(variant.lowercased()).inserted {
        aliases[row.owner].append(variant)
      }
    }
    var result = sources
    for i in result.indices { result[i].entries = [] }
    for (i, entry) in entries.enumerated() {
      result[entry.source].entries.append(LanguageTerm(spelling: entry.spelling,
        variants: aliases[i].joined(separator: "|"), note: entry.notes.joined(separator: " · ")))
    }
    return result
  }

  static func parse(_ csv: String) throws -> [LanguageTerm] {
    var known = Set<String>()
    return try csv.split(whereSeparator: \.isNewline).map { row in
      let parts = row.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
      guard !parts[0].isEmpty, parts.count <= 3, known.insert(parts[0].lowercased()).inserted
      else { throw Failure("Проверьте дубли и разделители в строке «\(row.prefix(50))».") }
      return LanguageTerm(spelling: parts[0], variants: parts.count > 1 ? parts[1] : "",
        note: parts.count > 2 ? parts[2] : "")
    }
  }
}

struct LanguageLibrary: Codable {
  var profiles = [LanguageProfile()]
  var prompts = [
    LanguagePrompt(name: "Бережная правка", body: "Собери обрывки фраз в естественные предложения. Исправь синтаксис, орфографию и пунктуацию. Сохрани порядок мыслей, факты, имена, даты, модальность и отрицания. Не пересказывай.", normalize: true, builtIn: true),
    LanguagePrompt(name: "Протокол встречи", body: "Составь протокол. Выдели темы, принятые решения, ответственных, сроки и нерешённые вопросы.", builtIn: true),
    LanguagePrompt(name: "Решения и поручения", body: "Перечисли решения и поручения, укажи исполнителей и сроки. Если сведений нет, пиши «Не указан».", builtIn: true),
    LanguagePrompt(name: "Открытые вопросы", body: "Какие вопросы остались без ответа? Для каждого укажи, что ещё предстоит уточнить.", builtIn: true),
    LanguagePrompt(name: "Краткое резюме", body: "Сформулируй суть встречи в пяти коротких тезисах.", builtIn: true)
  ]
  var dictionaries = [LanguageDictionary(name: "Видеосвязь", entries: [
    LanguageTerm(spelling: "Jitsi Meet", variants: "джитси мит|джит си мит", note: "Платформа конференций")])]
  var history = [LanguagePrompt]()
  var primary: UUID?
  var preferred: LanguageProfile { profiles.first { $0.id == primary } ?? profiles[0] }
  static var folder: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("VoXcribe/Language", isDirectory: true)
  }
  static var path: URL { folder.appendingPathComponent("library.json") }
  static func read() throws -> Self {
    guard FileManager.default.fileExists(atPath: path.path) else { return Self() }
    let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
    guard !value.profiles.isEmpty, value.prompts.contains(where: { $0.normalize && !$0.archived }),
      value.prompts.contains(where: { !$0.normalize && !$0.archived }) else { throw Failure("Проверьте библиотеку промптов.") }
    return value
  }
  func save() throws {
    try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: Self.path, options: .atomic)
  }
  static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
}

struct LanguageOrigin: Codable {
  var date = Date()
  var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  var source: String
  var fingerprint: String
  var profile: LanguageProfile
  var estimatedContext: Bool?

  var prompt: LanguagePrompt
  var glossaries: [LanguageDictionary]
  var anonymous: Bool
  var gap: Double
  var wholeDictionary: Bool
  var singleTracks: Set<Int>
  // Absent in older receipts and in normalization requests, which use JSON IDs.
  var transcript: TranscriptExport?
  var instructions = [String]()
  var returned = [String]()
  var tokens: Int?
  var elapsed = 0.0
  var references = [String:Double]()
  var reviewed: [String]?
  var title: String { "\(prompt.name) · v\(prompt.revision)" }

  mutating func useModelContext(_ tokens: Int?) {
    profile.context = tokens ?? LanguageProfile.fallbackContext
    estimatedContext = tokens == nil
  }

  var contextSummary: String {
    let value = profile.context.formatted() + " токенов"
    return estimatedContext == true ? "Лимит API неизвестен · для расчёта взято " + value : "Контекст · " + value
  }

  var mergedSummary: String? {
    guard glossaries.count > 1, let first = glossaries.first else { return nil }
    let count = glossaries.reduce(0) { $0 + $1.entries.count }
    return "Словарей объединено · \(glossaries.count)   Терминов · \(count)   Приоритет · \(first.name)"
  }

  var includesPeople: Bool { transcript?.includesPeople ?? true }
  var inputSummary: String {
    guard let transcript else { return "JSON · Время, участники и ссылки на реплики" }
    if transcript.format == .plain { return transcript.format.rawValue }
    var fields = [transcript.format.rawValue]
    if transcript.times || transcript.format.subtitles { fields.append("Время") }
    if transcript.people { fields.append("Участники") }
    if transcript.tracks { fields.append("Дорожки") }
    return fields.joined(separator: " · ")
  }

  static func read(_ url: URL) throws -> Self {
    try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }
  func publish(_ body: String, beside audio: URL, folder: URL? = nil) throws -> [URL] {
    let base = folder ?? audio.deletingPathExtension().appendingPathExtension("artifacts")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let name = prompt.name.replacingOccurrences(of: "/", with: "-").prefix(42)
    let stem = base.appendingPathComponent("\(name) · \(UUID().uuidString.prefix(8)).artifact")
    let doc = stem.appendingPathExtension(prompt.markdown ? "md" : "txt")
    let json = stem.appendingPathExtension("json")
    let data = try JSONEncoder().encode(self)
    try data.write(to: json, options: .withoutOverwriting)
    do { try Data(body.utf8).write(to: doc, options: .withoutOverwriting) }
    catch {
      if (try? Data(contentsOf: json)) == data { try? FileManager.default.removeItem(at: json) }
      throw error
    }
    return [doc,json]
  }
}
