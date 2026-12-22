import Foundation

/// Source-aware transcript records shared by the ASR worker and the app.
struct Chunk: Codable, Equatable {
  let time: Double
  var end: Double?
  let track: Int?
  let label: String
  var text: String
  struct Word: Codable, Equatable {
    let time: Double
    let end: Double
    let text: String
  }
  var words: [Word]?

  static func render(_ chunks: [Chunk]) -> String {
    grouped(chunks).map { group in
      let chunk = group[0]
      let ms = Int((chunk.time * 1000).rounded())
      let stamp = clockText(Double(ms / 1000)) + String(format: ".%03d", ms % 1000)
      let source = chunk.label.isEmpty ? "" : chunk.label + " — "
      return "[" + stamp + "] " + source + group.map(\.text).joined(separator: " ")
    }.joined(separator: "\n\n") + "\n"
  }

  static func grouped(_ chunks: [Chunk]) -> [[Chunk]] {
    let sorted = chunks.enumerated().sorted {
      ($0.element.time, $0.element.track ?? 0, $0.offset) < (
        $1.element.time, $1.element.track ?? 0, $1.offset
      )
    }
    // Join adjacent sentences from one utterance only after interleaving the tracks.
    var groups = [[Chunk]]()
    var messages = [Chunk]()
    for (_, chunk) in sorted {
      if let previous = messages.last, let end = previous.end,
        previous.track == chunk.track, previous.label == chunk.label,
        chunk.time >= end, chunk.time - end <= 0.75, chunk.time - previous.time < 12,
        previous.text.count + chunk.text.count < 260
      {
        let index = messages.count - 1
        messages[index].text += " " + chunk.text
        messages[index].end = chunk.end
        groups[index].append(chunk)
      } else {
        messages.append(chunk)
        groups.append([chunk])
      }
    }
    return groups
  }

  // Keep old [HH:MM:SS] TXT files readable and preserve user edits and free text.
  static func parse(_ text: String, labels: [String]) -> [Chunk] {
    let names = Set(labels + ["Микрофон", "Система", "Микс"]).sorted { $0.count > $1.count }
    var messages = [Chunk]()
    var lines = [String]()
    var time = 0.0
    var label = ""
    func flush() {
      let content = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      if !content.isEmpty {
        messages.append(
          Chunk(
            time: time, end: nil, track: labels.firstIndex(of: label), label: label, text: content))
      }
      lines.removeAll(keepingCapacity: true)
    }
    for line in text.components(separatedBy: "\n") {
      guard line.hasPrefix("["), let bracket = line.firstIndex(of: "]"),
        let seconds = timestamp(line[line.index(after: line.startIndex)..<bracket])
      else {
        lines.append(line)
        continue
      }
      flush()
      time = seconds
      let body = line[line.index(after: bracket)...].trimmingCharacters(in: .whitespaces)
      if let name = names.first(where: { body.hasPrefix($0 + " — ") }) {
        label = name
        lines.append(String(body.dropFirst(name.count + 3)))
      } else {
        label = labels.count == 1 ? labels[0] : ""
        lines.append(body)
      }
    }
    flush()
    return messages
  }

  static func timestamp(_ value: Substring) -> Double? {
    let parts = value.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, let h = Int(parts[0]), (0...999999).contains(h),
      let m = Int(parts[1]), (0..<60).contains(m), let s = Double(parts[2]), s >= 0, s < 60
    else { return nil }
    return Double(h * 3600 + m * 60) + s
  }
}
