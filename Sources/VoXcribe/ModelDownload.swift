import CoreML
import CryptoKit
import Foundation

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  let update: @Sendable (Int64) -> Void
  private let destination: URL
  // Delegate callbacks for this session run on one serial queue.
  private var continuation: CheckedContinuation<Void, Error>?
  init(destination: URL, update: @escaping @Sendable (Int64) -> Void) {
    self.destination = destination
    self.update = update
  }
  func fetch(_ url: URL) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 60
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    // Cancellation may arrive before the continuation is set.
    session.delegateQueue.isSuspended = true
    let task = session.downloadTask(with: url)
    task.priority = URLSessionTask.lowPriority
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { pending in
        continuation = pending
        session.delegateQueue.isSuspended = false
        task.resume()
        if Task.isCancelled { task.cancel() }
      }
    } onCancel: {
      task.cancel()
    }
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    do {
      guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
        response.url?.scheme == "https"
      else {
        throw Failure("Сервер не отдал файл модели. Повторите загрузку.")
      }
      try FileManager.default.moveItem(at: location, to: destination)
      continuation?.resume()
    } catch { continuation?.resume(throwing: error) }
    continuation = nil
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    continuation?.resume(throwing: error ?? Failure("Не удалось получить файл модели."))
    continuation = nil
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    update(totalBytesWritten)
  }
}

struct ModelAsset: Decodable, Sendable {
  let path: String
  var bytes: Int64
  var digest: String
  let repo: String
  var revision: String
  let remotePath: String

  init(from decoder: Decoder) throws {
    var row = try decoder.unkeyedContainer()
    path = try row.decode(String.self)
    bytes = try row.decode(Int64.self)
    digest = try row.decode(String.self)
    let url = try row.decode(URL.self)
    let pieces = url.pathComponents
    guard url.host == "huggingface.co", pieces.count > 5, pieces[3] == "resolve",
      !path.hasPrefix("/"), !path.split(separator: "/").contains("..")
    else { throw Failure("Ошибка каталога моделей.") }
    repo = pieces[1...2].joined(separator: "/")
    revision = pieces[4]
    remotePath = pieces.dropFirst(5).joined(separator: "/")
  }

  var url: URL {
    URL(string: "https://huggingface.co")!.appendingPathComponent(
      repo + "/resolve/" + revision + "/" + remotePath)
  }
  var relative: String { String(path.drop(while: { $0 != "/" }).dropFirst()) }
  static let catalog: [ModelAsset] = {
    guard let url = Bundle.main.url(forResource: "models", withExtension: "json"),
      let data = try? Data(contentsOf: url)
    else { return [] }
    return (try? JSONDecoder().decode([ModelAsset].self, from: data)) ?? []
  }()
  static func list(_ model: SpeechModel) -> [ModelAsset] {
    catalog.filter { $0.path.hasPrefix(model.directory + "/") }
  }

  func verify(at url: URL) throws {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var sha = SHA256()
    // Git stores a blob ID for small files and SHA-256 for LFS payloads.
    var git = Insecure.SHA1()
    git.update(data: Data("blob \(bytes)\0".utf8))
    var count: Int64 = 0
    while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
      try Task.checkCancellation()
      count += Int64(data.count)
      if digest.count == 64 { sha.update(data: data) } else { git.update(data: data) }
    }
    let result = digest.count == 64 ? Array(sha.finalize()) : Array(git.finalize())
    guard count == bytes, result.map({ String(format: "%02x", $0) }).joined() == digest else {
      throw Failure("Не удалось проверить файл \(relative). Повторите загрузку.")
    }
  }

  private struct Repo: Decodable {
    struct Entry: Decodable {
      struct LFS: Decodable { let sha256: String }
      let rfilename: String
      let blobId: String?
      let size: Int64?
      let lfs: LFS?
    }
    let sha: String
    let siblings: [Entry]
  }

  // Only follow revisions of the exact repositories and files in the release catalog.
  static func latest(_ assets: [ModelAsset]) async throws -> [ModelAsset] {
    var result = assets
    for repo in Set(assets.map(\.repo)) {
      let url = URL(string: "https://huggingface.co/api/models/\(repo)?blobs=true")!
      let (data, response) = try await URLSession.shared.data(
        for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw Failure("Не удалось проверить обновления.")
      }
      let info = try JSONDecoder().decode(Repo.self, from: data)
      for i in assets.indices where assets[i].repo == repo {
        guard info.sha.count == 40, info.sha.allSatisfy(\.isHexDigit),
          let item = info.siblings.first(where: { $0.rfilename == assets[i].remotePath }),
          let size = item.size, size > 0,
          let digest = item.lfs?.sha256 ?? item.blobId,
          digest.count == (item.lfs == nil ? 40 : 64), digest.allSatisfy(\.isHexDigit)
        else { throw Failure("В репозитории нет совместимой версии модели.") }
        result[i].revision = info.sha
        result[i].bytes = size
        result[i].digest = digest
      }
    }
    return result
  }
}

enum ModelStore {
  enum Stage: Sendable { case checking, downloading(Int64), preparing }
  enum Result { case installed, current }
  private static let receipt = ".voxcribe-version"

  static func signature(_ files: [ModelAsset]) -> String {
    files.map { $0.relative + " " + $0.digest }.sorted().joined(separator: "\n")
  }

  static func install(
    _ model: SpeechModel, at folder: URL, files: [ModelAsset],
    updating: Bool, stage: @escaping @Sendable (Stage) -> Void,
    progress: @escaping @Sendable (Int64) -> Void,
    fetch: @Sendable (ModelAsset, URL, @escaping @Sendable (Int64) -> Void) async throws -> Void = {
      file, dest, report in
      try await DownloadProgress(destination: dest, update: report).fetch(file.url)
    }
  ) async throws -> Result {
    guard !files.isEmpty else { throw Failure("Каталог моделей недоступен.") }
    let fm = FileManager.default
    let parent = folder.deletingLastPathComponent()
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    let temp = parent.appendingPathComponent(".install-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    let version = signature(files)
    let exists = fm.fileExists(atPath: folder.path)
    if exists {
      let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw Failure("Проверьте папку модели.")
      }
    }
    if updating && (model == .giga || model == .tiny) && model.isComplete(in: folder),
      (try? String(contentsOf: folder.appendingPathComponent(receipt), encoding: .utf8)) == version
    {
      return .current
    }
    // Reuse verified local files from earlier installations.
    var missing = [ModelAsset]()
    var verified = [ModelAsset]()
    for file in files {
      try Task.checkCancellation()
      let old = folder.appendingPathComponent(file.relative)
      if exists, (try? old.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
        (try? file.verify(at: old)) != nil
      {
        verified.append(file)
      } else {
        missing.append(file)
      }
    }
    try Task.checkCancellation()
    if missing.isEmpty && model.isComplete(in: folder) { return .current }
    for file in verified {
      try Task.checkCancellation()
      let dst = temp.appendingPathComponent(file.relative)
      try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.copyItem(at: folder.appendingPathComponent(file.relative), to: dst)
    }
    let bytes = missing.reduce(Int64(0)) { $0 + $1.bytes }
    if bytes > 0 { stage(.downloading(bytes)) }
    var completed: Int64 = 0
    for file in missing.sorted(by: { $0.bytes > $1.bytes }) {
      try Task.checkCancellation()
      let dest = temp.appendingPathComponent(file.relative)
      try fm.createDirectory(
        at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      let offset = completed
      try await fetch(file, dest) { progress(offset + min(file.bytes, $0)) }
      try file.verify(at: dest)
      completed += file.bytes
      progress(completed)
    }
    stage(.preparing)
    if model == .tiny {
      // Only unpack the two pinned and SHA-256 verified archives in the staging folder.
      for file in files {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-d", temp.appendingPathComponent(file.relative).path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("Не удалось распаковать TinyASR.") }
      }
    }
    if model == .giga {
      for name in model.components {
        try Task.checkCancellation()
        let package = temp.appendingPathComponent("GigaAMv4" + name + ".mlpackage")
        let compiled = try await MLModel.compileModel(at: package)
        defer { try? fm.removeItem(at: compiled) }
        try fm.copyItem(at: compiled, to: temp.appendingPathComponent(name + ".mlmodelc"))
        try fm.removeItem(at: package)
      }
    }
    guard model.isComplete(in: temp) else { throw Failure("Неполный комплект файлов модели.") }
    for name in model.components {
      try Task.checkCancellation()
      let config = MLModelConfiguration()
      config.computeUnits = .cpuOnly
      _ = try await MLModel.load(
        contentsOf: temp.appendingPathComponent(name + ".mlmodelc"), configuration: config)
    }
    try version.write(to: temp.appendingPathComponent(receipt), atomically: true, encoding: .utf8)
    try Task.checkCancellation()
    if exists {
      _ = try fm.replaceItemAt(folder, withItemAt: temp)
    } else {
      try fm.moveItem(at: temp, to: folder)
    }
    return .installed
  }
}
