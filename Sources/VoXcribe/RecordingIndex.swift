import Foundation
import SQLite3

/// The index contains only paths and derived metadata. Audio and transcripts stay in place.
final class RecordingIndex {
  private var db: OpaquePointer?
  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  struct Metadata: Codable {
    let size: Int
    let modified: Date
    let date: Date
    let seconds: Double
    let source: String
  }
  init?(_ url: URL, readOnly: Bool = false) {
    if readOnly {
      guard sqlite3_open_v2(url.path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { return nil }
      return
    }
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard sqlite3_open(url.path, &db) == SQLITE_OK,
      sqlite3_exec(
        db,
        """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS recordings(path TEXT PRIMARY KEY, info BLOB);
        CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY, path TEXT UNIQUE, bookmark BLOB);
        """, nil, nil, nil) == SQLITE_OK
    else { return nil }
  }
  deinit { sqlite3_close(db) }

  private func statement(_ sql: String, path: String? = nil) -> OpaquePointer? {
    var q: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { return nil }
    if let path { sqlite3_bind_text(q, 1, path, -1, Self.transient) }
    return q
  }
  struct Location {
    let id: UUID
    let bookmark: Data?
    func locate(_ file: URL) -> ProjectFolder? {
      if let project = ProjectFolder.find(file), project.info.id == id { return project }
      var stale = false
      if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark,
          options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
          let project = try? ProjectFolder.open(url), project.info.id == id { return project }
      return nil
    }
  }
  func locations() -> [String: Location] {
    var result = [String: Location]()
    guard let q = statement("SELECT path,id,bookmark FROM projects") else { return result }
    defer { sqlite3_finalize(q) }
    while sqlite3_step(q) == SQLITE_ROW {
      guard let path = sqlite3_column_text(q,0), let s = sqlite3_column_text(q,1),
        let id = UUID(uuidString: String(cString:s)) else { continue }
      let data = sqlite3_column_blob(q,2).map { Data(bytes:$0,count:Int(sqlite3_column_bytes(q,2))) }
      result[String(cString:path)] = Location(id:id, bookmark:data)
    }
    return result
  }
  func load() -> [(String, Metadata?)]? {
    guard let q = statement("SELECT path,info FROM recordings ORDER BY rowid DESC") else {
      return nil
    }
    defer { sqlite3_finalize(q) }
    var list = [(String, Metadata?)]()
    while true {
      let result = sqlite3_step(q)
      if result == SQLITE_DONE { return list }
      guard result == SQLITE_ROW, let raw = sqlite3_column_text(q, 0) else { return nil }
      var info: Metadata?
      if let bytes = sqlite3_column_blob(q, 1) {
        info = try? JSONDecoder().decode(
          Metadata.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(q, 1))))
      }
      list.append((String(cString: raw), info))
    }
  }
  func update(_ path: String, _ info: Metadata) {
    guard let data = try? JSONEncoder().encode(info),
      let q = statement("UPDATE recordings SET info=?2 WHERE path=?1", path: path)
    else { return }
    defer { sqlite3_finalize(q) }
    _ = data.withUnsafeBytes {
      sqlite3_bind_blob(q, 2, $0.baseAddress, Int32(data.count), Self.transient)
    }
    sqlite3_step(q)
  }
  func change(add: [String] = [], remove: [String] = [], replace: Bool = false, project: ProjectFolder? = nil) -> Bool {
    guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
    var committed = false
    defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
    if replace && sqlite3_exec(db, "DELETE FROM recordings; DELETE FROM projects", nil, nil, nil) != SQLITE_OK {
      return false
    }
    for (paths, sql) in [
      (add, "INSERT OR IGNORE INTO recordings(path) VALUES(?)"),
      (remove.filter { !add.contains($0) }, "DELETE FROM recordings WHERE path=?"),
      (remove.filter { !add.contains($0) }, "DELETE FROM projects WHERE path=?"),
    ] {
      for path in paths {
        guard let q = statement(sql, path: path) else { return false }
        defer { sqlite3_finalize(q) }
        guard sqlite3_step(q) == SQLITE_DONE else { return false }
      }
    }
    if let project {
      guard let q = statement("INSERT OR REPLACE INTO projects(id,path,bookmark) VALUES(?,?,?)", path: project.info.id.uuidString) else { return false }
      defer { sqlite3_finalize(q) }
      sqlite3_bind_text(q, 2, project.audio.path, -1, Self.transient)
      if let mark = try? project.root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
        _ = mark.withUnsafeBytes { sqlite3_bind_blob(q,3,$0.baseAddress,Int32(mark.count),Self.transient) }
      }
      guard sqlite3_step(q) == SQLITE_DONE else { return false }
    }
    committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
    return committed
  }
}

struct RecordingSections {
  let created = Date()
  let ordered: [Clip]
  private(set) var days = [String]()
  private(set) var items = [String: [Clip]]()
  init(_ clips: [Clip]) {
    // Migration and renaming can insert an old project at the end of the index.
    // Sort actual instants before grouping, preserving input order for ties.
    ordered = clips.sorted { $0.date > $1.date }
    for clip in ordered {
      let day = clip.day
      if items[day] == nil { days.append(day) }
      items[day, default: []].append(clip)
    }
  }
}
