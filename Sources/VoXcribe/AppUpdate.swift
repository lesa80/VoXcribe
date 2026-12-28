import Foundation
import CryptoKit
import Darwin

// Stage beside the running bundle so installation can use a single filesystem swap.
final class AppUpdate {
  private let app: URL
  private let original: UInt64
  let folder: URL
  private var next: URL { folder.appendingPathComponent("VoXcribe.app") }
  private var backup: URL { folder.appendingPathComponent("previous.app.backup") }
  private var keepBackup = false

  private static func identity(_ url: URL) throws -> UInt64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory,
          let number = attributes[.systemFileNumber] as? NSNumber else {
      throw Failure("Не удалось проверить папку приложения.")
    }
    return number.uint64Value
  }

  private init(app: URL) throws {
    self.app = app
    original = try Self.identity(app)
    let parent = app.deletingLastPathComponent()
    let stage = parent.appendingPathComponent(".VoXcribe-" + UUID().uuidString, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                              attributes: [.posixPermissions: 0o700])
    } catch {
      throw Failure("Нет доступа к папке приложения. Перенесите VoXcribe в «Программы» или обновите вручную.")
    }
    folder = stage
  }

  deinit {
    if !keepBackup { try? FileManager.default.removeItem(at: folder) }
  }

  static func download(_ release: GitHubRelease, app: URL, installed: String,
                       verifying: @MainActor () -> Void) async throws -> AppUpdate {
    guard let zip = release.zip, release.checksum != nil, release.newer(than: installed),
          zip == GitHubRelease.releases.appendingPathComponent("download/v\(release.version)/VoXcribe-\(release.version).zip")
    else { throw Failure("Нет проверенного ZIP для этого выпуска. Откройте страницу выпуска.") }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (file, response) = try await session.download(from: zip)
    defer { try? FileManager.default.removeItem(at: file) }
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
      throw Failure("Не удалось скачать ZIP с GitHub. Повторите попытку позже.")
    }
    try Task.checkCancellation()
    await verifying()
    return try prepare(archive: file, release: release, app: app, installed: installed)
  }

  static func prepare(archive: URL, release: GitHubRelease, app: URL, installed: String) throws -> AppUpdate {
    guard release.newer(than: installed), let checksum = release.checksum else {
      throw Failure("Выпуск не подходит для обновления.")
    }
    let input = try FileHandle(forReadingFrom: archive)
    defer { try? input.close() }
    var hash = SHA256()
    while let block = try input.read(upToCount: 1 << 20), !block.isEmpty {
      try Task.checkCancellation()
      hash.update(data: block)
    }
    guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == checksum else {
      throw Failure("Контрольная сумма ZIP не совпала. Обновление отменено.")
    }
    let update = try AppUpdate(app: app)
    try verifyInfo(app, version: installed)
    try run("/usr/bin/ditto", ["-x", "-k", archive.path, update.folder.path],
            failure: "Не удалось распаковать обновление. Проверьте свободное место.")
    _ = try identity(update.next)
    try verifyInfo(update.next, version: release.version)
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", update.next.path],
            failure: "Не удалось проверить подпись новой версии.")
    if usesLocalSigning(app) {
      try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path],
              failure: "Не удалось проверить установленную копию VoXcribe.")
      let signer = app.appendingPathComponent("Contents/Resources/local-sign.sh")
      try run("/bin/bash", ["-p", signer.path, app.path, update.next.path],
              failure: "Не удалось подтвердить локальную подпись. Проверьте ключ VoXcribe Local Signing. Приложение не заменено.")
    }
    return update
  }

  static func usesLocalSigning(_ app: URL) -> Bool {
    FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/LocalSigning.id").path)
  }

  private static func verifyInfo(_ bundle: URL, version: String) throws {
    let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
    let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    guard info?["CFBundleIdentifier"] as? String == "app.voxcribe.macos",
          info?["CFBundleExecutable"] as? String == "VoXcribe",
          info?["CFBundleShortVersionString"] as? String == version,
          FileManager.default.isExecutableFile(atPath: bundle.appendingPathComponent("Contents/MacOS/VoXcribe").path)
    else { throw Failure("Не совпадает версия или идентификатор VoXcribe. Обновление отменено.") }
    if let minimum = info?["LSMinimumSystemVersion"] as? String {
      let os = ProcessInfo.processInfo.operatingSystemVersion
      let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
      if current.compare(minimum, options: .numeric) == .orderedAscending {
        throw Failure("Для этой версии требуется macOS \(minimum) или новее.")
      }
    }
  }

  private static func run(_ path: String, _ arguments: [String], failure: String) throws {
    try Task.checkCancellation()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(failure) }
  }

  // Called only at the final, synchronous quit decision on the main thread.
  func install(relaunch: (URL, URL) throws -> Void = AppUpdate.relaunch) throws {
    guard try Self.identity(app) == original else {
      throw Failure("Приложение уже изменилось. Повторите проверку.")
    }
    try FileManager.default.moveItem(at: next, to: backup)
    guard renamex_np(app.path, backup.path, UInt32(RENAME_SWAP)) == 0 else {
      throw Failure("Не удалось заменить приложение. Обновите VoXcribe вручную.")
    }
    keepBackup = true
    do {
      try relaunch(app, backup)
    } catch {
      if renamex_np(app.path, backup.path, UInt32(RENAME_SWAP)) == 0 {
        keepBackup = false
        throw Failure("Не удалось подготовить перезапуск. Восстановлена прежняя версия.")
      }
      throw Failure("Откройте VoXcribe вручную. Резервная копия находится в \(backup.path)")
    }
  }

  private static func relaunch(_ app: URL, _ backup: URL) throws {
    // The helper is local. Paths are positional arguments, never interpolated into shell code.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-p", "-c", #"""
      while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
      /usr/bin/open "$2" && exit 0
      if [[ "$(/usr/bin/stat -f %i "$2")" == "$4" ]] && /bin/mv "$2" "$3.failed"; then
        /bin/mv "$3" "$2" || /bin/mv "$3.failed" "$2"
        /usr/bin/open "$2"
      fi
      /usr/bin/osascript -e 'display alert "Не удалось открыть обновление VoXcribe" message "Проверьте версию приложения и повторите установку вручную."'
      """#, "--", String(getpid()), app.path, backup.path, String(try identity(app))]
    process.currentDirectoryURL = URL(fileURLWithPath: "/")
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
  }
}
