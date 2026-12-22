import Foundation

enum TranscriptTest {
  static func run(in folder: URL) throws {
    let names = ["Анна","Илья"]
    let a = TranscriptArchive(engine: "test", duration: 90, segments: [
      Chunk(time: 1, end: 2, track: 0, label: names[0], text: "Привет 👩🏻‍💻!"),
      Chunk(time: 2.3, end: 5, track: 0, label: names[0], text: "Начнём в среду утром.",
            words: [.init(time: 4, end: 4.8, text: "утром.")]),
      Chunk(time: 3, end: 4.5, track: 1, label: names[1], text: "Хорошо."),
    ])
    let path = folder.appendingPathComponent("Сверка (2).txt")
    let edited = a.original.replacingOccurrences(of: "среду", with: "пятницу")
    try a.save(edited, to: path)
    let file = try String(contentsOf: path, encoding: .utf8)
    let loaded = TranscriptArchive.read(path, text: file, duration: 90)
    precondition(loaded.original == a.original && file == edited && loaded.segments == a.segments)
    for review in [false,true] {
      let doc = TranscriptDocument(archive: loaded, text: edited, labels: names, review: review)
      precondition(doc.rows.count == 2 && doc.cues.count == 3)
      precondition(doc.active(at: 0).isEmpty && doc.active(at: 2).isEmpty && doc.active(at: 5).isEmpty)
      precondition(doc.active(at: 4.2).count == 2 && doc.active(at: 4.5).count == 1)
      let hit = doc.active(at: 4.2).first { $0.row == 0 }!
      let string = doc.display as NSString
      precondition(string.substring(with: hit.word!) == "утром.")
      precondition(string.substring(with: hit.phrase).contains("пятницу"))
      if review {
        precondition(doc.changes.map { string.substring(with: $0.range) } == ["среду","пятницу"])
        precondition(doc.changes.first!.removed && !doc.changes.last!.removed)
      } else { precondition(doc.display == edited && doc.changes.isEmpty) }
    }
    precondition(loaded.history?.count == 1 && loaded.revisedText() == edited)
    let extended = edited + "👩🏻‍💻"
    let revised = try loaded.save(extended, to: folder.appendingPathComponent("Правки.txt"))
    precondition(revised.history?.count == 2 && revised.revisedText() == extended && revised.original == a.original)
    let initial = TranscriptDocument(archive: loaded, text: file, labels: names, review: true)
    let changed = edited.replacingOccurrences(of: "пятницу", with: "воскресенье 🐾")
    let freshBody = initial.rows[0].clean.replacingOccurrences(of: "пятницу", with: "воскресенье 🐾")
    let fast = TranscriptDocument(archive: loaded, text: changed, labels: names, review: true, previous: initial, replacement: (initial.rows[0].sourceBody!, freshBody))
    let fresh = TranscriptDocument(archive: loaded, text: changed, labels: names, review: true)
    precondition(fast.reused == 1 && fast.display == fresh.display && fast.cues == fresh.cues)
    precondition(fast.rows.map(\.sourceBody) == fresh.rows.map(\.sourceBody))
    precondition(fast.changes.map(\.range) == fresh.changes.map(\.range))
    let one = String(edited.prefix { $0 != "\n" })
    let removed = TranscriptDocument(archive: loaded, text: one, labels: names, review: true)
    precondition(removed.rows.last?.removed == true && removed.active(at: 3.5).count == 1)
    let old = "Введение\n[00:00:10] Анна — Да\n[00:00:15] Илья — Нет"
    let fallback = TranscriptArchive(engine: "txt", duration: 20, segments: [], original: old)
    let legacy = TranscriptDocument(archive: fallback, text: old, labels: names, review: false)
    precondition(legacy.display == old && legacy.active(at: 0).isEmpty)
    precondition(legacy.active(at: 15).first?.row == 2 && legacy.active(at: 20).isEmpty)
    let noTime = TranscriptDocument(archive: fallback, text: "Свободный текст", labels: [], review: false)
    precondition(noTime.cues.isEmpty)
    // Identical replies, a prior deletion and an expanded diff all shift display ranges.
    let header = "[00:00:01] Анна — "
    let second = "[00:00:02] Илья — "
    let third = "[00:00:03] Анна — "
    let baseline = header + "Привет 👋🏻!\r\n" + second + "Да\r\n" + third + "Да\r\n"
    let repeated = TranscriptArchive(engine: "txt", duration: 10, segments: [], original: baseline)
    let current = header + "Да\r\n" + third + "Да\r\n"
    for compare in [true, false] {
      let doc = TranscriptDocument(archive: repeated, text: current, labels: names, review: compare)
      let row = doc.rows.last!
      let revised = row.replacingBody(in: current, with: "Ещё раз 👩🏻‍💻\nИ всё.")
      precondition(revised == header + "Да\r\n" + third + "Ещё раз 👩🏻‍💻\nИ всё.\r\n")
      precondition(row.replacingBody(in: "коротко", with: "Нет") == nil)
      let after = TranscriptDocument(archive: repeated, text: revised!, labels: names, review: compare)
      precondition(after.rows.last?.time == 3 && after.rows.last?.label == names[0])
      precondition(after.rows.last?.clean == "Ещё раз 👩🏻‍💻\nИ всё.")
      precondition(after.active(at: 4).first?.row == row.id)
      if compare {
        precondition(doc.rows[1].removed)
        precondition(doc.rows[1].replacingBody(in: current, with: "Нет") == nil)
      }
    }
    precondition(TranscriptDocument.containsTimestamp("Фраза\n[00:00:03.012] Новый блок"))
    precondition(!TranscriptDocument.containsTimestamp("Встреча в 10:00"))
    print("PASS isolated chat edits, repeated replies, deleted rows, CRLF, emoji and timestamps")
    let source = folder.appendingPathComponent("оригинал.aiff")
    try Data().write(to: source)
    let info = TranscriptArchive.sidecar(path)
    let plan = try RecordingTrash([source], history: [source.path: [path.path,info.path]])
    precondition(Set(plan.artifacts.map(\.id)) == Set([info,path]))
    do { try a.save("Другой", to: path); throw Failure("Перезаписан результат") } catch is CocoaError {}
    print("PASS timed words, overlaps, gaps, Unicode diff, saved edits, linked JSON and legacy TXT")
  }
}
