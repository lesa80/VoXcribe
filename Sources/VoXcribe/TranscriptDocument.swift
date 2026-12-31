import Foundation

// The text file is always the editable version. A saved copy inherits the first ASR baseline.
struct TranscriptArchive: Codable {
  let version: Int
  let engine: String
  let duration: Double
  let original: String
  let segments: [Chunk]
  // Older transcripts may have an independent timed baseline for playback.
  var aligned: [Chunk]?
  var alignedText: String?
  var parentFile: String?
  var versionName: String?
  struct Revision: Codable {
    let savedAt: Date
    let start: Int
    let removed: Int
    let inserted: String
  }
  private(set) var history: [Revision]?

  // Read the old marker without decoding or re-encoding the processing request.
  private enum LegacyKey: String, CodingKey { case normalization }

  init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    version = try fields.decode(Int.self, forKey: .version)
    engine = try fields.decode(String.self, forKey: .engine)
    duration = try fields.decode(Double.self, forKey: .duration)
    original = try fields.decode(String.self, forKey: .original)
    segments = try fields.decode([Chunk].self, forKey: .segments)
    aligned = try fields.decodeIfPresent([Chunk].self, forKey: .aligned)
    alignedText = try fields.decodeIfPresent(String.self, forKey: .alignedText)
    history = try fields.decodeIfPresent([Revision].self, forKey: .history)
    parentFile = try fields.decodeIfPresent(String.self, forKey: .parentFile)
    versionName = try fields.decodeIfPresent(String.self, forKey: .versionName)
    let legacy = try decoder.container(keyedBy: LegacyKey.self)
    if legacy.contains(.normalization), try !legacy.decodeNil(forKey: .normalization),
       versionName == nil || versionName == "Нормализованная" {
      versionName = "Ранее обработанная"
    }
  }

  func revisedText() -> String {
    guard let history, !history.isEmpty else { return original }
    let text = NSMutableString(string: original)
    for item in history {
      guard item.start >= 0, item.start <= text.length, item.removed >= 0,
        item.removed <= text.length - item.start else { return original }
      text.replaceCharacters(in: NSRange(location: item.start, length: item.removed), with: item.inserted)
    }
    return text as String
  }

  init(engine: String, duration: Double, segments: [Chunk], original: String? = nil) {
    version = 1
    self.engine = engine
    self.duration = duration
    self.segments = segments
    self.original = original ?? Chunk.render(segments)
  }

  static func sidecar(_ text: URL) -> URL {
    text.deletingPathExtension().appendingPathExtension("transcript.json")
  }

  static func read(_ path: URL, text: String, duration: Double) -> TranscriptArchive {
    if let data = try? Data(contentsOf: sidecar(path)),
      let file = try? JSONDecoder().decode(Self.self, from: data),
      file.version == 1, abs(file.duration - duration) < 0.1,
      file.segments.allSatisfy({ $0.time >= 0 && $0.time <= duration + 1 }),
      file.segments.isEmpty || Chunk.render(file.segments).utf8.elementsEqual(file.original.utf8)
    { return file }
    return Self(engine: "txt", duration: duration, segments: [], original: text)
  }

  @discardableResult
  func save(_ text: String, to path: URL) throws -> Self {
    let json = Self.sidecar(path)
    var copy = self
    let before = revisedText()
    if !before.utf8.elementsEqual(text.utf8) {
      var prefix = 0
      for (x, y) in zip(before, text) {
        guard x == y && String(x).utf8.elementsEqual(String(y).utf8) else { break }
        prefix += 1
      }
      let common = before.prefix(prefix)
      let a = before.dropFirst(prefix)
      let b = text.dropFirst(prefix)
      var suffix = 0
      for (x, y) in zip(a.reversed(), b.reversed()) {
        guard String(x).utf8.elementsEqual(String(y).utf8) else { break }
        suffix += 1
      }
      let edit = Revision(savedAt: Date(), start: common.utf16.count,
        removed: a.dropLast(suffix).utf16.count, inserted: String(b.dropLast(suffix)))
      copy.history = (history ?? []) + [edit]
      // Verify that replay preserves the exact encoding of composed characters.
      if !copy.revisedText().utf8.elementsEqual(text.utf8) {
        copy.history = (history ?? []) + [Revision(savedAt: Date(), start: 0,
          removed: before.utf16.count, inserted: text)]
      }
    }
    let data = try JSONEncoder().encode(copy)
    try data.write(to: json, options: .withoutOverwriting)
    do { try Data(text.utf8).write(to: path, options: .withoutOverwriting) }
    catch {
      if (try? Data(contentsOf: json)) == data { try? FileManager.default.removeItem(at: json) }
      throw error
    }
    return copy
  }
}

// All text offsets are UTF-16 so that AppKit selections also work for emoji and combining marks.
struct TranscriptDocument {
  struct Change {
    let range: NSRange
    let removed: Bool
  }
  struct Word: Equatable {
    let start: Double
    let end: Double
    let range: NSRange
  }
  struct Cue: Equatable {
    let row: Int
    let start: Double
    let end: Double
    let range: NSRange
    var words: [Word] = []
  }
  struct Row: Identifiable {
    let id: Int
    let time: Double?
    let label: String
    let track: Int?
    let body: NSRange
    // In review mode body includes deletions. Only this range addresses the editable TXT.
    let sourceBody: NSRange?
    let clean: String
    let removed: Bool
    let changes: [Change]
    let cues: [Cue]

    var turn: Voice.Turn? {
      guard let start = cues.first?.start else { return nil }
      return Voice.Turn(row: id, start: start, end: cues.map(\.end).max() ?? start)
    }

    func replacingBody(in text: String, with replacement: String) -> String? {
      guard let sourceBody, let range = Range(sourceBody, in: text),
        text[range].utf8.elementsEqual(clean.utf8) else { return nil }
      return text.replacingCharacters(in: range, with: replacement)
    }
  }
  struct Hit: Equatable {
    let row: Int
    let phrase: NSRange
    let word: NSRange?
  }
  let id = UUID()
  private(set) var display = ""
  private var lengthUTF16 = 0
  private mutating func add(_ value: String) {
    display += value
    lengthUTF16 += value.utf16.count
  }
  struct Voice: Identifiable {
    enum ID: Hashable { case track(Int), label(String) }
    struct Turn {
      let row: Int
      let start: Double
      let end: Double
    }
    let id: ID
    let name: String
    var turns = [Turn]()
    var seconds = 0.0

    // Search message boundaries, not the individual cues inside a merged message.
    func neighbors(at time: Double?) -> (previous: Turn?, active: Turn?, next: Turn?) {
      guard let time else { return (nil, nil, turns.first) }
      var lo = 0, hi = turns.count
      while lo < hi {
        let mid = (lo + hi) / 2
        if turns[mid].start <= time + 0.0005 { lo = mid + 1 } else { hi = mid }
      }
      let current = lo > 0 && (turns[lo - 1].end > time || abs(turns[lo - 1].start - time) < 0.001)
      let before = lo - (current ? 2 : 1)
      return (before >= 0 ? turns[before] : nil, current ? turns[lo - 1] : nil, lo < turns.count ? turns[lo] : nil)
    }
  }
  private(set) var voices = [Voice]()
  private(set) var rows = [Row]()
  private(set) var changes = [Change]()
  private(set) var cues = [Cue]()
  private var maxEnds = [Double]()

  func voiceID(for row: Int?) -> Voice.ID? {
    guard let row, rows.indices.contains(row) else { return nil }
    let message = rows[row]
    if let track = message.track, voices.indices.contains(track), voices[track].id == .track(track) {
      return .track(track)
    }
    return .label(message.label)
  }

  func active(at time: Double) -> [Hit] {
    var lo = 0, hi = cues.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if cues[mid].start <= time { lo = mid + 1 } else { hi = mid }
    }
    var found = [Hit]()
    while lo > 0 && maxEnds[lo - 1] > time {
      lo -= 1
      let c = cues[lo]
      if time < c.end {
        let word = c.words.last { $0.start <= time && time < $0.end }
        found.append(Hit(row: c.row, phrase: c.range, word: word?.range))
      }
    }
    return found
  }

  private struct Part {
    let time: Double?
    let label: String
    var sourceBody: NSRange
    let prefix: String
    var body: String
    let suffix: String
    var key: String { "\(time ?? -1)|\(label)" }
  }
  private static let stamp = try! NSRegularExpression(
    pattern: #"(?m)^\[([0-9]{1,6}:[0-9]{1,2}:[0-9]{1,2}(?:\.[0-9]+)?)\][ \t]*"#)
  static func containsTimestamp(_ text: String) -> Bool {
    stamp.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
  }

  private static func split(_ string: String, labels: [String]) -> [Part] {
    let ns = string as NSString
    let names = Set(labels + ["Микрофон","Система","Микс"]).sorted { $0.count > $1.count }
    var starts = [(Int,Int,Double?)]()
    for hit in stamp.matches(in: string, range: NSRange(location: 0, length: ns.length)) {
      if let t = Chunk.timestamp(ns.substring(with: hit.range(at: 1))[...]) {
        starts.append((hit.range.location, NSMaxRange(hit.range), t))
      }
    }
    if starts.first?.0 != 0 && ns.length > 0 { starts.insert((0,0,nil), at: 0) }
    return starts.indices.map { i in
      let (at, body, time) = starts[i]
      let end = i+1 < starts.count ? starts[i+1].0 : ns.length
      let raw = ns.substring(with: NSRange(location: body, length: end-body))
      let name = time == nil ? nil : names.first { raw.hasPrefix($0 + " — ") }
      let offset = body + (name.map { $0.utf16.count + 3 } ?? 0)
      var last = end
      while last > offset && [10,13].contains(ns.character(at: last-1)) { last -= 1 }
      return Part(time: time, label: name ?? (labels.count == 1 ? labels[0] : ""),
        sourceBody: NSRange(location: offset, length: last-offset),
        prefix: ns.substring(with: NSRange(location: at, length: offset-at)),
        body: ns.substring(with: NSRange(location: offset, length: last-offset)),
        suffix: ns.substring(with: NSRange(location: last, length: end-last)))
    }
  }

  private struct Baseline {
    let groups: [[Chunk]]
    let names: [String]
    let old: [Part]
    init(_ archive: TranscriptArchive, _ labels: [String], review: Bool) {
      let aligned = review ? nil : archive.aligned
      groups = aligned?.map { [$0] } ?? Chunk.grouped(archive.segments)
      names = Array(Set(labels + archive.segments.map(\.label)))
      old = TranscriptDocument.split(aligned == nil ? archive.original : archive.alignedText ?? archive.original, labels: names)
    }
  }
  private struct Rendered {
    let part: Part
    let stop: Double?
    let range: NSRange
    let row: Int
  }
  private let sourceParts: [Part]
  private let sourceText: String
  private let baseIndex: Baseline
  private var rendered = [Int:Rendered]()
  let review: Bool
  private(set) var reused = 0

  // The caller supplies a previous snapshot only for the same loaded archive.
  init(archive: TranscriptArchive, text: String, labels: [String], review: Bool,
       previous: TranscriptDocument? = nil, replacement: (NSRange, String)? = nil) {
    self.review = review
    let previous = archive.aligned != nil && previous?.review != review ? nil : previous
    let index = previous?.baseIndex ?? Baseline(archive, labels, review: review)
    baseIndex = index
    let groups = index.groups
    let old = index.old
    let current: [Part]
    if let previous, let (range, body) = replacement,
      !body.hasSuffix("\n"), !body.hasSuffix("\r"), !Self.containsTimestamp(body),
      let at = previous.sourceParts.firstIndex(where: { $0.sourceBody == range }),
      let span = Range(range, in: previous.sourceText),
      previous.sourceText.replacingCharacters(in: span, with: body).utf8.elementsEqual(text.utf8) {
      // An inline chat edit cannot add or delete speaker headers. Keep the parsed
      // timestamps and shift only the subsequent editable ranges.
      var parts = previous.sourceParts
      let delta = body.utf16.count - range.length
      parts[at].body = body
      parts[at].sourceBody.length += delta
      if delta != 0 {
        for j in (at+1)..<parts.count { parts[j].sourceBody.location += delta }
      }
      current = parts
    } else if let previous, previous.sourceText.utf8.elementsEqual(text.utf8) {
      current = previous.sourceParts
    } else {
      current = (review ? archive.original : archive.alignedText ?? archive.original).utf8.elementsEqual(text.utf8) ? old : Self.split(text, labels: index.names)
    }
    sourceText = text
    sourceParts = current
    let displayBefore = previous.map { $0.display as NSString }
    var byKey = [String: [Int]]()
    for i in old.indices.reversed() { byKey[old[i].key, default: []].append(i) }
    var next = 0
    var stops = [Double:Double]()
    var limit = archive.duration
    for t in Set(current.compactMap(\.time)).sorted(by: >) { stops[t] = limit; limit = t }
    for part in current {
      while let i = byKey[part.key]?.last, i < next { byKey[part.key]?.removeLast() }
      let match = byKey[part.key]?.popLast()
      if let i = match {
        if review { for j in next..<i { appendDeleted(old[j], labels: labels) } }
        next = i+1
      }
      let startPosition = lengthUTF16
      let rowIndex = rows.count
      let stop = part.time.flatMap { stops[$0] }
      defer {
        if let match {
          rendered[match] = Rendered(part: part, stop: stop,
            range: NSRange(location: startPosition, length: lengthUTF16-startPosition), row: rowIndex)
        }
      }
      if let match, let previous, let displayBefore, let cached = previous.rendered[match],
        cached.stop == stop, cached.part.prefix.utf8.elementsEqual(part.prefix.utf8),
        cached.part.suffix.utf8.elementsEqual(part.suffix.utf8), cached.part.body.utf8.elementsEqual(part.body.utf8),
        previous.review == review || (part.prefix == old[match].prefix && part.suffix == old[match].suffix
          && part.body.utf8.elementsEqual(old[match].body.utf8)) {
        add(displayBefore.substring(with: cached.range))
        reuse(previous.rows[cached.row], source: part.sourceBody, delta: startPosition-cached.range.location)
        continue
      }
      let base = match.map { old[$0] }
      let group = match.flatMap { groups.indices.contains($0) ? groups[$0] : nil } ?? []
      let track = group.first?.track ?? labels.firstIndex(of: part.label)
      let start = changes.count
      _ = appendDiff(base?.prefix ?? "", part.prefix, review)
      let offset = lengthUTF16
      let mapping = appendDiff(base?.body ?? "", part.body, review)
      let range = NSRange(location: offset, length: lengthUTF16-offset)
      _ = appendDiff(base?.suffix ?? "", part.suffix, review)
      let row = rows.count
      var phrases = [Cue]()
      if let t = part.time, !part.body.isEmpty {
        if group.isEmpty {
          phrases.append(Cue(row: row, start: t, end: stops[t] ?? archive.duration, range: range))
        } else {
          var pos = 0
          for segment in group {
            let length = segment.text.utf16.count
            defer { pos += length+1 }
            let source = NSRange(location: pos, length: length)
            let span = group.count == 1 ? range : mapping.map(source) ?? range
            var cue = Cue(row: row, start: segment.time, end: segment.end ?? stops[t] ?? archive.duration, range: span)
            let ns = segment.text as NSString
            var cursor = 0
            for word in segment.words ?? [] where !word.text.isEmpty {
              let r = ns.range(of: word.text, options: [], range: NSRange(location: cursor, length: length-cursor))
              guard r.location != NSNotFound else { continue }
              cursor = NSMaxRange(r)
              if let mapped = mapping.map(NSRange(location: pos + r.location, length: r.length), exact: true) {
                cue.words.append(Word(start: word.time, end: word.end, range: mapped))
              }
            }
            phrases.append(cue)
          }
        }
      }
      cues += phrases
      rows.append(Row(id: row, time: part.time, label: part.label, track: track, body: range,
        sourceBody: part.sourceBody, clean: part.body, removed: false, changes: Array(changes[start...]), cues: phrases))
    }
    if review { for i in next..<old.count { appendDeleted(old[i], labels: labels) } }
    voices = labels.enumerated().map { Voice(id: .track($0.offset), name: $0.element) }
    var extras = [String:Int]()
    for row in rows where !row.removed {
      // TXT stamps round to milliseconds. Seek to the precise first cue to activate the right row.
      guard let turn = row.turn, turn.start.isFinite, turn.start >= 0, turn.start <= archive.duration else { continue }
      let index: Int
      if let track = row.track, labels.indices.contains(track) {
        index = track
      } else if let existing = extras[row.label] {
        index = existing
      } else {
        index = voices.count
        extras[row.label] = index
        voices.append(Voice(id: .label(row.label), name: row.label.isEmpty ? "Запись" : row.label))
      }
      voices[index].turns.append(turn)
      for cue in row.cues { voices[index].seconds += max(0, cue.end - cue.start) }
    }
    for index in voices.indices {
      voices[index].turns.sort { ($0.start, $0.row) < ($1.start, $1.row) }
    }
    cues.sort { ($0.start,$0.row) < ($1.start,$1.row) }
    for cue in cues { maxEnds.append(max(maxEnds.last ?? 0, cue.end)) }
  }

  private mutating func reuse(_ row: Row, source: NSRange, delta: Int) {
    reused += 1
    let id = rows.count
    func shift(_ r: NSRange) -> NSRange { NSRange(location: r.location + delta, length: r.length) }
    let edits = delta == 0 ? row.changes : row.changes.map { Change(range: shift($0.range), removed: $0.removed) }
    let phrases = delta == 0 && row.id == id ? row.cues : row.cues.map { cue in
      Cue(row: id, start: cue.start, end: cue.end, range: shift(cue.range), words: cue.words.map {
        Word(start: $0.start, end: $0.end, range: shift($0.range))
      })
    }
    changes += edits
    cues += phrases
    rows.append(Row(id: id, time: row.time, label: row.label, track: row.track, body: shift(row.body),
      sourceBody: source, clean: row.clean, removed: false, changes: edits, cues: phrases))
  }

  private mutating func appendDeleted(_ part: Part, labels: [String]) {
    let begin = lengthUTF16
    add(part.prefix)
    let body = NSRange(location: lengthUTF16, length: part.body.utf16.count)
    add(part.body + (part.suffix.isEmpty ? "\n" : part.suffix))
    let change = Change(range: NSRange(location: begin, length: lengthUTF16-begin), removed: true)
    changes.append(change)
    rows.append(Row(id: rows.count, time: part.time, label: part.label, track: labels.firstIndex(of:part.label),
      body: body, sourceBody: nil, clean: "", removed: true, changes: [change], cues: []))
  }

  private struct Mapping {
    var replacements = [(NSRange, NSRange)]()
    var pairs = [(NSRange,NSRange)]()
    func map(_ source: NSRange, exact: Bool = false) -> NSRange? {
      var result: NSRange?
      for (a,b) in pairs {
        let overlap = NSIntersectionRange(source,a)
        guard overlap.length > 0 else { continue }
        let dest = NSRange(location: b.location + overlap.location - a.location, length: overlap.length)
        if exact { if overlap.length == source.length { return dest }; continue }
        result = result.map { NSUnionRange($0,dest) } ?? dest
      }
      if !exact {
        for (old, new) in replacements where NSIntersectionRange(old, source).length > 0 {
          result = result.map { NSUnionRange($0,new) } ?? new
        }
      }
      return result
    }
  }
  private static let tokens = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_]+|\s+|[^\s]"#)
  private mutating func appendDiff(_ old: String, _ new: String, _ review: Bool) -> Mapping {
    var map = Mapping()
    func tokenize(_ s: String) -> [String] {
      let ns = s as NSString
      return Self.tokens.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
    if old.utf8.elementsEqual(new.utf8) {
      map.pairs.append((NSRange(location: 0, length: old.utf16.count), NSRange(location: lengthUTF16, length: new.utf16.count)))
      add(new)
      return map
    }
    let a = tokenize(old), b = tokenize(new)
    var removed = Set<Int>(), inserted = Set<Int>()
    // Bound worst-case work for pasted, wholly unrelated free-form text.
    if a.count+b.count > 4000 {
      removed = Set(a.indices); inserted = Set(b.indices)
    } else {
      for op in b.difference(from: a, by: { $0.utf8.elementsEqual($1.utf8) }) {
        switch op {
        case .remove(let i,_,_): removed.insert(i)
        case .insert(let i,_,_): inserted.insert(i)
        }
      }
    }
    var i = 0, j = 0, offset = 0
    var deletionStart: Int?
    var afterDeletion = false
    while i < a.count || j < b.count {
      if removed.contains(i) {
        if deletionStart == nil { deletionStart = offset }
        if review {
          changes.append(Change(range: NSRange(location: lengthUTF16, length: a[i].utf16.count), removed: true))
          add(a[i])
          afterDeletion = true
        }
        offset += a[i].utf16.count; i += 1
      } else if inserted.contains(j) {
        if afterDeletion { add(" "); afterDeletion = false }
        let replacement = NSRange(location: lengthUTF16, length: b[j].utf16.count)
        if let begin = deletionStart {
          map.replacements.append((NSRange(location: begin, length: offset-begin), replacement))
        }
        if review { changes.append(Change(range: replacement, removed: false)) }
        add(b[j]); j += 1
      } else {
        afterDeletion = false
        deletionStart = nil
        let n = a[i].utf16.count
        // A model word may include punctuation or several Unicode tokens.
        if let previous = map.pairs.last, NSMaxRange(previous.0) == offset,
          NSMaxRange(previous.1) == lengthUTF16 {
          let index = map.pairs.count - 1
          map.pairs[index].0.length += n
          map.pairs[index].1.length += n
        } else {
          map.pairs.append((NSRange(location: offset, length: n), NSRange(location: lengthUTF16, length: n)))
        }
        add(b[j]); offset += n; i += 1; j += 1
      }
    }
    return map
  }
}
