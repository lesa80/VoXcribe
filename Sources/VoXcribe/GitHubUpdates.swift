import Foundation
import Combine

struct GitHubRelease: Equatable {
  static let project = URL(string: "https://github.com/lesa80/VoXcribe")!
  static let releases = project.appendingPathComponent("releases")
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
    let url = URL(string: "https://api.github.com/repos/lesa80/VoXcribe/releases?per_page=100")!
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("VoXcribe", forHTTPHeaderField: "User-Agent")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: request)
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

  private let defaults: UserDefaults
  private var lastAttempt: Date?
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    automatic = defaults.object(forKey: "automaticUpdateChecks") as? Bool ?? true
  }

  func checkIfDue() {
    guard automatic else { return }
    if let lastAttempt, Date().timeIntervalSince(lastAttempt) < (error == nil ? 86400 : 3600) { return }
    check()
  }

  func check() {
    guard !checking else { return }
    checking = true
    error = nil
    lastAttempt = Date()
    Task {
      defer { checking = false }
      do {
        latest = try await GitHubRelease.fetch()
        checkedAt = Date()
      } catch let error as GitHubRelease.PublicQuotaExceeded {
        self.error = error.localizedDescription + " Для проверки через GitHub CLI используйте команду ниже."
      } catch {
        self.error = "Не удалось проверить обновления на GitHub. Проверьте подключение и повторите попытку."
      }
    }
  }
}
