import Foundation

struct TranscriptExport: Codable, Equatable {
  enum Format: String, CaseIterable, Codable {
    case dialogue = "Диалог", plain = "Только текст", markdown = "Markdown", srt = "SRT", vtt = "WebVTT"
    var subtitles: Bool { self == .srt || self == .vtt }
    var ext: String {
      switch self {
      case .dialogue, .plain: "txt"
      case .markdown: "md"
      case .srt: "srt"
      case .vtt: "vtt"
      }
    }
  }
  var format = Format.dialogue
  var times = true
  var people = true
  var tracks = false

  static func lastExport(in defaults: UserDefaults = .standard) -> Self {
    guard let data = defaults.data(forKey: "transcriptExportOptions"),
      let options = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    return options
  }

  func rememberExport(in defaults: UserDefaults = .standard) {
    defaults.set(try? JSONEncoder().encode(self), forKey: "transcriptExportOptions")
  }

  private func stamp(_ ms: Int) -> String {
    clockText(Double(ms / 1000)) + String(format: format == .srt ? ",%03d" : ".%03d", ms % 1000)
  }

  var includesPeople: Bool { format != .plain && people }

  func renderRow(_ row: TranscriptDocument.Row, number count: Int, speaker: String, track: String?) throws -> String {
    if format == .plain { return row.clean }
    var names = [String]()
    if people, !speaker.isEmpty { names.append(speaker) }
    if let track, tracks || (people && names.isEmpty), !names.contains(track) { names.append(track) }
    var who = names.joined(separator: " · ")
    if !who.isEmpty && format == .markdown { who = "**" + who + "**" }
    let line = (who.isEmpty ? "" : who + " — ") + row.clean
    if !format.subtitles {
      let prefix = times ? (row.time.map { "[" + clockText($0) + "] " } ?? "") : ""
      return prefix + line
    }
    guard let start = row.cues.map(\.start).min(), let end = row.cues.map(\.end).max(),
          start >= 0, end > start, end < 1e9 else {
      throw Failure("У реплики №\(count) нет интервала. Выберите текстовый формат.")
    }
    let first = Int((start * 1000).rounded())
    let last = max(first + 1, Int((end * 1000).rounded()))
    let text = line.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
      .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
    let index = format == .srt ? "\(count)\n" : ""
    return index + stamp(first) + " --> " + stamp(last) + "\n" + text
  }

  func join(_ rows: [String]) -> String {
    (format == .vtt ? "WEBVTT\n\n" : "") + rows.joined(separator: "\n\n") + "\n"
  }

  func render(_ doc: TranscriptDocument, labels: [String], limit: Int = .max) throws -> String {
    var result = [String]()
    for row in doc.rows where !row.removed && !row.clean.isEmpty {
      if result.count >= limit { break }
      let track = row.track.flatMap { labels.indices.contains($0) ? labels[$0] : nil }
      result.append(try renderRow(row, number: result.count + 1, speaker: row.label, track: track))
    }
    guard !result.isEmpty else { throw Failure("Нет текста для экспорта.") }
    return join(result)
  }
}
