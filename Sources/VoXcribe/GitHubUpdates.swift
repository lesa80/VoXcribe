import Foundation
import Combine
import AppKit

struct GitHubRelease: Equatable {
  static let project = URL(string: "https://github.com/lesa80/VoXcribe")!
  static let releases = project.appendingPathComponent("releases")
  static let manifestURL = URL(string: "https://raw.githubusercontent.com/lesa80/VoXcribe/main/latest.json")!
  let version: String
  let prerelease: Bool
  let zip: URL?
  let dmg: URL?
  let checksum: String?
  var page: URL { Self.releases.appendingPathComponent("tag/v" + version) }

  private struct Item: Decodable {
    struct Asset: Decodable {
      let name: String
      let state: String
      let digest: String?
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
  }

  private static func numbers(_ version: String) -> [Int]? {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    let values = parts.compactMap { Int($0) }
    guard values.count == 3, values.allSatisfy({ $0 >= 0 }),
          values.map(String.init).joined(separator: ".") == version else { return nil }
    return values
  }

  func newer(than installed: String) -> Bool {
    guard let local = Self.numbers(installed), let remote = Self.numbers(version) else { return false }
    return local.lexicographicallyPrecedes(remote)
  }

  private struct Manifest: Decodable {
    struct Checksums: Decodable {
      let zip: String
      let dmg: String
    }
    let version: String
    let prerelease: Bool
    let sha256: Checksums
  }

  struct InvalidManifest: LocalizedError {
    var errorDescription: String? { "Неверные данные в latest.json. Проверьте обновления позже." }
  }

  static func parseManifest(_ data: Data) throws -> Self {
    guard data.count <= 16384, let info = try? JSONDecoder().decode(Manifest.self, from: data),
          let parts = numbers(info.version), parts.allSatisfy({ $0 < 1_000_000_000 }),
          [info.sha256.zip, info.sha256.dmg].allSatisfy({
            $0.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil
          }) else { throw InvalidManifest() }
    let base = releases.appendingPathComponent("download/v" + info.version)
    let name = "VoXcribe-" + info.version
    return Self(version: info.version, prerelease: info.prerelease,
      zip: base.appendingPathComponent(name + ".zip"), dmg: base.appendingPathComponent(name + ".dmg"),
      checksum: info.sha256.zip)
  }

  static func parse(_ data: Data) throws -> Self {
    // GitHub's /latest skips pre-releases, which are the project's distribution channel.
    var best: Self?
    for item in try JSONDecoder().decode([Item].self, from: data) where !item.draft {
      guard item.tag_name.hasPrefix("v") else { continue }
      let version = String(item.tag_name.dropFirst())
      guard numbers(version) != nil else { continue }
      let base = releases.appendingPathComponent("download/v" + version)
      let name = "VoXcribe-" + version
      func asset(_ ext: String) -> Item.Asset? {
        item.assets.first { $0.state == "uploaded" && $0.name == name + "." + ext }
      }
      let archive = asset("zip")
      let digest = archive?.digest
      let valid = digest?.range(of: #"\Asha256:[0-9a-f]{64}\z"#, options: .regularExpression) != nil
      let release = Self(version: version, prerelease: item.prerelease,
        zip: archive.map { base.appendingPathComponent($0.name) },
        dmg: asset("dmg").map { base.appendingPathComponent($0.name) },
        checksum: valid ? digest.map { String($0.dropFirst(7)) } : nil)
      if let best, !release.newer(than: best.version) { continue }
      best = release
    }
    guard let best else { throw Failure("На GitHub пока нет опубликованных версий VoXcribe.") }
    return best
  }

  struct PublicQuotaExceeded: LocalizedError {
    var errorDescription: String? { "Лимит GitHub API исчерпан. Повторите проверку позже." }
  }

  static func parseResponse(_ data: Data, response: URLResponse) throws -> Self {
    if let http = response as? HTTPURLResponse, [403, 429].contains(http.statusCode),
       http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
      throw PublicQuotaExceeded()
    }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure("GitHub не ответил на запрос. Повторите проверку позже.")
    }
    return try parse(data)
  }

  static func fetch() async throws -> Self {
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    return try await fetch { try await session.data(for: $0) }
  }

  static func fetch(using load: (URLRequest) async throws -> (Data, URLResponse)) async throws -> Self {
    // The raw GitHub URL can serve a cached release for five minutes, including after a manual retry.
    let freshURL = manifestURL.appending(queryItems: [URLQueryItem(name: "check", value: UUID().uuidString)])
    var manifest = URLRequest(url: freshURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    manifest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
    let result = try? await load(manifest)
    try Task.checkCancellation()
    // Only fall back on transport or HTTP failure. Never ignore a malformed manifest.
    if let (data, response) = result, (response as? HTTPURLResponse)?.statusCode == 200 {
      return try parseManifest(data)
    }

    let url = URL(string: "https://api.github.com/repos/lesa80/VoXcribe/releases?per_page=100")!
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("VoXcribe", forHTTPHeaderField: "User-Agent")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try await load(request)
    return try parseResponse(data, response: response)
  }

  // The Terminal script and the title bar use the same release and version rules.
  func updateInfo(installed: String) throws -> String {
    guard Self.numbers(installed) != nil else { throw Failure("Не удалось определить установленную версию.") }
    guard newer(than: installed) else { return "current" }
    guard let checksum else {
      throw Failure("Нет ZIP с контрольной суммой SHA-256. Откройте страницу выпуска на GitHub.")
    }
    return version + " " + checksum
  }
}

extension Session {
  var updateBlocker: String? {
    if capturing || busy || pendingSaves > 0 || pendingAutoStop != nil || meetingRecording {
      return waiting ? "Перед обновлением отключите ожидание речи." : "Завершите запись и дождитесь её сохранения."
    }
    if transcription.importing != nil || !exports.isEmpty || recordings.exporting || recordings.deleting || recordings.merging ||
        recordings.movieJob.busy || recordings.editing?.saving == true {
      return "Дождитесь завершения работы с файлами."
    }
    if transcription.download != nil || transcription.hasBackgroundWork || transcription.phase == .preparing ||
        transcription.phase == .running || transcription.languageWork?.task != nil {
      return "Дождитесь завершения загрузки моделей и обработки записей."
    }
    if transcription.hasUnsavedEdits || settingsEdits?.unsaved == true {
      return "Сохраните изменения в транскрипции или настройках перед обновлением."
    }
    if recordings.editing != nil || recordings.movieEditor != nil {
      return "Перед обновлением завершите монтаж и вернитесь к проекту."
    }
    return nil
  }
}

@MainActor final class GitHubUpdates: ObservableObject {
  @Published private(set) var latest: GitHubRelease?
  @Published private(set) var checking = false
  @Published private(set) var error: String?
  @Published private(set) var checkedAt: Date?
  @Published var automatic: Bool {
    didSet {
      defaults.set(automatic, forKey: "automaticUpdateChecks")
      if automatic { check() }
    }
  }

  @Published private(set) var installation: String?
  @Published private(set) var installIssue: String?
  private var installTask: Task<Void, Never>?
  private var prepared: AppUpdate?

  func install(in session: Session) {
    guard !checking, installation == nil, error == nil, let release = latest,
          let installed = AppFooter.version, release.newer(than: installed) else { return }
    installIssue = session.updateBlocker
    guard installIssue == nil else { return }
    installation = "Скачиваем VoXcribe \(release.version)…"
    installTask = Task {
      defer { installation = nil; installTask = nil; prepared = nil }
      do {
        let update = try await AppUpdate.download(release, app: Bundle.main.bundleURL, installed: installed) {
          self.installation = "Проверяем архив и подпись…"
        }
        try Task.checkCancellation()
        installIssue = session.updateBlocker
        guard installIssue == nil else { return }
        prepared = update
        installation = "Перезапускаем VoXcribe…"
        NSApp.terminate(nil)
      } catch {
        guard !Task.isCancelled else { return }
        installIssue = (error as? Failure)?.errorDescription ?? "Обновление не установлено. Повторите попытку или скачайте файл вручную."
      }
    }
  }

  func cancelInstall() {
    if prepared == nil { installTask?.cancel() }
  }

  func installBeforeQuit(in session: Session) -> Bool {
    guard let prepared else { return true }
    installIssue = session.updateBlocker
    guard installIssue == nil else { return false }
    do {
      try prepared.install()
      return true
    } catch {
      installIssue = error.localizedDescription
      return false
    }
  }

  private let defaults: UserDefaults
  private var lastAttempt: Date?
  private let fetchRelease: () async throws -> GitHubRelease

  init(defaults: UserDefaults = .standard, fetchRelease: @escaping () async throws -> GitHubRelease = GitHubRelease.fetch) {
    self.defaults = defaults
    self.fetchRelease = fetchRelease
    automatic = defaults.object(forKey: "automaticUpdateChecks") as? Bool ?? true
  }

  func checkIfDue(openingSettings: Bool = false) {
    guard automatic else { return }
    if !openingSettings, let lastAttempt, Date().timeIntervalSince(lastAttempt) < (error == nil ? 86400 : 3600) { return }
    check()
  }

  func check() {
    guard !checking, installation == nil else { return }
    installIssue = nil
    checking = true
    error = nil
    lastAttempt = Date()
    Task {
      defer { checking = false }
      do {
        latest = try await fetchRelease()
        checkedAt = Date()
      } catch let error as GitHubRelease.InvalidManifest {
        latest = nil
        self.error = error.localizedDescription
      } catch let error as GitHubRelease.PublicQuotaExceeded {
        self.error = error.localizedDescription + " Для проверки через GitHub CLI используйте команду ниже."
      } catch {
        self.error = "Не удалось проверить обновления на GitHub. Проверьте подключение и повторите попытку."
      }
    }
  }
}
