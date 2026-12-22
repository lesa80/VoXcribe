import Foundation

struct AudioExportJob: Identifiable, Codable {
  let id: String
  let destination: Export.Destination
  var folder: URL { Recorder.recovery.appendingPathComponent(id, isDirectory: true) }
  var title: String {
    switch destination {
    case .automatic(let date, _, let prefix):
      return Export.Destination.filename(date, prefix)
    case .chosen(let url), .derived(let url): return url.lastPathComponent
    }
  }
  init?(folder: URL, destination: Export.Destination) {
    guard UUID(uuidString: folder.lastPathComponent) != nil,
      folder.deletingLastPathComponent().standardizedFileURL.path
        == Recorder.recovery.standardizedFileURL.path
    else { return nil }
    id = folder.lastPathComponent
    self.destination = destination
  }

  static func store(_ tasks: [Self]) {
    UserDefaults.standard.set(try? JSONEncoder().encode(tasks), forKey: "pendingExports")
  }
  static func restore() -> [Self] {
    guard let data = UserDefaults.standard.data(forKey: "pendingExports"),
      let jobs = try? JSONDecoder().decode([Self].self, from: data)
    else { return [] }
    var seen = Set<String>()
    return jobs.filter {
      UUID(uuidString: $0.id) != nil && seen.insert($0.id).inserted
        && (try? $0.folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }
  }
}
