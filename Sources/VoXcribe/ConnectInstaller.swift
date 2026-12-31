import AppKit
import Foundation

struct JitsiSite: Equatable {
  static let telemost = JitsiSite(name: "Яндекс Телемост", host: "telemost.yandex.ru")
  static let product = "Jitsi Meet"
  var name = ""
  var host = ""
  var embeddedHost = ""
  var title: String { name.isEmpty ? Self.product : name }
  var server: String { embeddedHost.isEmpty ? host : embeddedHost }
  var key: String { host + "|" + server }

  func validated() throws -> JitsiSite {
    func domain(_ value: String) throws -> String {
      let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let url = raw.hasPrefix("https://") ? String(raw.dropFirst(8)) : raw
      let host = url.hasSuffix("/") ? String(url.dropLast()) : url
      guard !host.isEmpty, host.count <= 253,
        host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
          !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
            && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }), URL(string: "https://" + host)?.host == host
      else { throw Failure("Укажите домен HTTPS без порта, пути, имени комнаты и символа *.") }
      return host
    }
    let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.hasPrefix("."), label.utf8.count <= 128,
      label.rangeOfCharacter(
        from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))) == nil
    else { throw Failure("Сократите название и уберите начальную точку, слеши или двоеточие.") }
    let outer = try domain(host)
    let inner =
      embeddedHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? outer : try domain(embeddedHost)
    guard outer != Self.telemost.host, inner != Self.telemost.host else {
      throw Failure("Для этого адреса подключите Яндекс Телемост отдельно.")
    }
    return JitsiSite(name: label, host: outer, embeddedHost: inner == outer ? "" : inner)
  }
}

enum ConnectInstaller {
  static let id = "mhimmafgmladelmookcmbnjcpcbeaehk"
  static let root = URL.applicationSupportDirectory.appending(path: "VoXcribe/Connect")
  static let folder = root.appending(path: "VoXcribe Connect")
  static let host = "app.voxcribe.connect"
  static let registration = URL.applicationSupportDirectory.appending(
    path: "Google/Chrome/NativeMessagingHosts/" + host + ".json")
  static let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/VoXcribeBridge")
  static let endpoint = root.appending(path: "endpoint")
  static let launch = root.appending(path: "launch")
  static var prepared: Bool {
    FileManager.default.fileExists(atPath: folder.appending(path: "manifest.json").path)
      && FileManager.default.fileExists(atPath: registration.path)
  }
  static func prepare() throws {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
  static var installedManifest: [String: Any]? {
    guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else {
      return nil
    }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
  // Read the previous installation's actual allowlist, including older embedded setups.
  static var site: JitsiSite {
    guard let manifest = installedManifest,
      let hosts = manifest["host_permissions"] as? [String],
      let scripts = manifest["content_scripts"] as? [[String: Any]],
      let matches = scripts.first?["matches"] as? [String],
      let outer = hosts.first, let inner = matches.first, hosts.contains(inner)
    else { return JitsiSite() }
    func host(_ pattern: String) -> String {
      guard pattern.hasPrefix("https://"), pattern.hasSuffix("/*") else { return "*" }
      return String(pattern.dropFirst(8).dropLast(2))
    }
    let site = JitsiSite(
      name: UserDefaults.standard.string(forKey: "jitsiSiteName") ?? "",
      host: host(outer), embeddedHost: host(inner))
    return (try? site.validated()) ?? JitsiSite()
  }
  static let telemostPattern = "https://telemost.yandex.ru/*"
  static var hasTelemost: Bool {
    (installedManifest?["host_permissions"] as? [String])?.contains(telemostPattern) == true
  }
  static var installedVersion: String? { installedManifest?["version"] as? String }

  // Only upgrade a configured installation. Do not create a profile, enable monitoring,
  // add permissions or replace a newer copy when an older app is launched.
  static func updateIfNeeded() throws -> Bool {
    guard prepared else { return false }
    guard let bundled = Bundle.main.resourceURL?.appending(path: "VoXcribe Connect/manifest.json"),
      let incoming = try JSONSerialization.jsonObject(with: Data(contentsOf: bundled)) as? [String: Any],
      let current = installedManifest, let from = current["version"] as? String,
      let to = incoming["version"] as? String,
      [from, to].allSatisfy({ $0.range(of: #"^[0-9]+(\.[0-9]+){0,3}$"#, options: .regularExpression) != nil })
    else { throw Failure("Не удалось проверить версию VoXcribe Connect.") }
    guard from.compare(to, options: .numeric) == .orderedAscending else { return false }
    let saved = site
    var domains = Set([saved.host, saved.server].filter { !$0.isEmpty }.map { "https://\($0)/*" })
    if hasTelemost { domains.insert(telemostPattern) }
    guard let key = incoming["key"] as? String, current["key"] as? String == key,
      let previous = current["permissions"] as? [String],
      let requested = incoming["permissions"] as? [String],
      Set(requested).isSubset(of: previous),
      let hosts = current["host_permissions"] as? [String], Set(hosts) == domains
    else { throw Failure("Проверьте разрешения и выберите «Обновить расширение…» в меню VoXcribe Connect.") }
    try install(site: saved)
    return true
  }

  static func install(site input: JitsiSite, telemost: Bool = hasTelemost) throws {
    let onlyTelemost = telemost && input.host.isEmpty
    let site = onlyTelemost ? JitsiSite.telemost : try input.validated()
    let fm = FileManager.default
    guard let bundled = Bundle.main.resourceURL?.appending(path: "VoXcribe Connect"),
      fm.isExecutableFile(atPath: helper.path),
      fm.fileExists(atPath: bundled.appending(path: "manifest.json").path)
    else {
      throw Failure("Откройте собранное приложение VoXcribe.app. Компоненты Chrome не найдены.")
    }
    try prepare()
    let tmp = root.appending(path: UUID().uuidString)
    try fm.copyItem(at: bundled, to: tmp)
    defer { try? fm.removeItem(at: tmp) }
    let manifestURL = tmp.appending(path: "manifest.json")
    guard
      var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL))
        as? [String: Any]
    else { throw Failure("Не удалось прочитать манифест расширения.") }
    let page = "https://\(site.host)/*"
    let server = "https://\(site.server)/*"
    var hosts = page == server ? [page] : [page, server]
    if telemost && !onlyTelemost { hosts.append(telemostPattern) }
    manifest["host_permissions"] = hosts
    for key in ["content_scripts", "web_accessible_resources"] {
      guard var entries = manifest[key] as? [[String: Any]], !entries.isEmpty else {
        throw Failure("Не удалось настроить доступ к сайту встречи.")
      }
      for i in entries.indices { entries[i]["matches"] = [server] }
      if telemost {
        var extra = entries
        for i in extra.indices {
          extra[i]["matches"] = [telemostPattern]
          if extra[i]["world"] as? String == "MAIN" {
            extra[i]["js"] = ["video.js", "telemost.js", "adapter.js"]
          }
        }
        entries = onlyTelemost ? extra : entries + extra
      }
      manifest[key] = entries
    }
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
      .write(to: manifestURL, options: .atomic)
    try registerHost()
    if fm.fileExists(atPath: folder.path) {
      _ = try fm.replaceItemAt(folder, withItemAt: tmp)
    } else {
      try fm.moveItem(at: tmp, to: folder)
    }
  }
  static func registerHost() throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: registration.deletingLastPathComponent(), withIntermediateDirectories: true)
    let object: [String: Any] = [
      "name": host, "description": "VoXcribe Connect", "path": helper.path,
      "type": "stdio", "allowed_origins": ["chrome-extension://" + id + "/"],
    ]
    let bytes = try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    if (try? Data(contentsOf: registration)) != bytes {
      try bytes.write(to: registration, options: .atomic)
    }
  }
  static func openChrome() throws {
    guard
      let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
    else {
      throw Failure("Google Chrome не найден в macOS.")
    }
    NSWorkspace.shared.open(
      [URL(string: "chrome://extensions/")!], withApplicationAt: chrome,
      configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
  }
  static func copyPath() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(folder.path, forType: .string)
  }
}

// The endpoint name is generated per launch and shared only via the user's private folder.
final class ConnectPort {
  private var port: CFMessagePort?
  private let delivery = DispatchQueue(label: "vox.connect.packets", qos: .userInitiated)
  let audio = MeetingAudio()
  private let videoLock = NSLock()
  private var activeVideo: MeetingVideo?
  var video: MeetingVideo? { videoLock.withLock { activeVideo } }
  func setVideo(_ next: MeetingVideo?) { videoLock.withLock { activeVideo = next } }
  private var handler: ((Data) -> Data)?
  @MainActor func listen(_ handler: @escaping (Data) -> Data) throws {
    guard port == nil else { return }
    try ConnectInstaller.prepare()
    self.handler = handler
    let id = UUID().uuidString
    var ctx = CFMessagePortContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil, release: nil, copyDescription: nil)
    let callback: CFMessagePortCallBack = { _, _, bytes, raw in
      guard let raw, let bytes, CFDataGetLength(bytes) <= 131072 else { return nil }
      let server = Unmanaged<ConnectPort>.fromOpaque(raw).takeUnretainedValue()
      let input = bytes as Data
      let decoder = JSONDecoder()
      if input.first == 91 {
        guard let batch = try? decoder.decode([BrowserEvent].self, from: input),
          batch.count <= 16, batch.allSatisfy({ $0.type == "pcm" }) else { return nil }
        server.audio.consume(batch)
        return Unmanaged.passRetained(Data("{}".utf8) as CFData)
      }
      if let e = try? decoder.decode(BrowserEvent.self, from: input), e.type == "pcm" || e.type == "video" {
        if e.type == "video" { server.video?.consume(e) }
        else { server.audio.consume([e]) }
        let reply = (try? JSONEncoder().encode(["n":e.n])) ?? Data()
        return Unmanaged.passRetained(reply as CFData)
      }
      let result = DispatchQueue.main.sync { server.handler?(input) ?? Data() }
      return Unmanaged.passRetained(result as CFData)
    }
    guard
      let local = CFMessagePortCreateLocal(
        nil, ("app.voxcribe." + id) as CFString, callback, &ctx, nil)
    else {
      throw Failure("Не удалось создать канал VoXcribe Connect.")
    }
    try id.write(to: ConnectInstaller.endpoint, atomically: true, encoding: .utf8)
    port = local
    CFMessagePortSetDispatchQueue(local, delivery)
  }
  deinit { if let port { CFMessagePortInvalidate(port) } }
}
