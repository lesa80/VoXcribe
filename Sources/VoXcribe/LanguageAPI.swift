import Foundation
import Security

struct LanguageProfile: Codable, Identifiable, Equatable {
  var id = UUID()
  var name = "На этом Mac"
  var address = "http://127.0.0.1:1234/v1"
  var model = ""
  // Historical profiles contain a manual value. Live requests always resolve it again.
  static let fallbackContext = 16_384
  var context = LanguageProfile.fallbackContext
  var blockBudget: Int { max(0, context / 2) }
  var timeout = 180
  var token = false

  var local: Bool {
    ["localhost","127.0.0.1","[::1]"].contains(URL(string: address)?.host?.lowercased() ?? "")
  }
  func endpoint(_ path: String) throws -> URL {
    guard let url = URL(string: address), let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.scheme == "https" || (local && url.scheme == "http")
    else { throw Failure("Укажите HTTPS-адрес API без ключа и параметров. Для localhost можно использовать HTTP.") }
    return url.appendingPathComponent(path)
  }
  // Bind credentials to the exact base address, even when editing an existing profile.
  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.voxcribe.llm",
     kSecAttrAccount as String: id.uuidString + "|" + address]
  }
  func store(_ value: String) throws {
    _ = try endpoint("models")
    let data = [kSecValueData as String: Data(value.utf8)]
    var status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(data) { _, v in v } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure("Связка ключей недоступна (\(status)).") }
  }
  func forget() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw Failure("Не удалось удалить ключ (\(status)).")
    }
  }
  func secret() throws -> String {
    var result: CFTypeRef?
    var q = query
    q[kSecReturnData as String] = true
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
      let bytes = result as? Data, let value = String(data: bytes, encoding: .utf8), !value.isEmpty
    else { throw Failure("Ключ для этого адреса недоступен. Проверьте подключение в настройках.") }
    return value
  }
}

struct LanguageRequest: Codable {
  let system: String
  let input: String
  var size: Int { system.utf8.count + input.utf8.count }
}

struct LanguageModel: Identifiable {
  let id: String
  let context: Int?

  init?(_ item: [String: Any]) {
    guard let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    self.id = id
    // The loaded context may differ from both the training window and the VRAM estimate.
    let fields = ["n_ctx", "context_length", "max_model_len", "context_window", "max_context_length"]
    context = fields.lazy.compactMap { key -> Int? in
      guard let raw = item[key], CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
        let n = Int(String(describing: raw)), n > 0 else { return nil }
      return n
    }.first
  }
}

struct LanguageReply {
  let text: String
  let model: String
  var tokens: Int?
  var models = [LanguageModel]()
}

final class LanguageAPI: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  static func catalogue(for profile: LanguageProfile, key: String = "") async throws -> [LanguageModel] {
    var lookup = profile
    lookup.timeout = min(profile.timeout, 8)
    // Some chat endpoints do not support the optional model catalogue.
    let reply = try? await call(lookup, request: nil, key: key)
    try Task.checkCancellation()
    return reply?.models ?? []
  }

  static func context(for profile: LanguageProfile) async throws -> Int? {
    let models = try await catalogue(for: profile)
    return models.first { $0.id == profile.model }?.context
  }

  static func call(_ profile: LanguageProfile, request: LanguageRequest?, key: String = "") async throws -> LanguageReply {
    let url = try profile.endpoint(request == nil ? "models" : "chat/completions")
    var req = URLRequest(url: url, timeoutInterval: Double(profile.timeout))
    if let request {
      guard !profile.model.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure("Укажите модель.") }
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try JSONSerialization.data(withJSONObject: [
        "model": profile.model, "stream": false,
        "messages": [["role":"system","content":request.system],["role":"user","content":request.input]]
      ])
    }
    if profile.token {
      let value = try key.isEmpty ? profile.secret() : key
      guard !value.contains(where: \.isNewline) else { throw Failure("Проверьте формат ключа.") }
      req.setValue("Bearer " + value, forHTTPHeaderField: "Authorization")
    }
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = Double(profile.timeout)
    let session = URLSession(configuration: config, delegate: LanguageAPI(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    try Task.checkCancellation()
    let (data, response) = try await session.data(for: req)
    return try parse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, models: request == nil)
  }

  static func parse(_ data: Data, status: Int, models: Bool) throws -> LanguageReply {
    switch status {
    case 200..<300: break
    case 401,403: throw Failure("Нет доступа. Проверьте ключ и права на модель.")
    case 429: throw Failure("Лимит API исчерпан. Повторите позже.")
    case 404: throw Failure("Проверьте базовый адрес и идентификатор модели.")
    case 400,413: throw Failure("Сервер отклонил запрос. Проверьте модель и уменьшите размер блока.")
    default: throw Failure("Ответ API · HTTP \(status). Перенаправления отключены.")
    }
    let json = try JSONSerialization.jsonObject(with: data) as? [String:Any]
    if models {
      var seen = Set<String>()
      let items = (json?["data"] as? [[String:Any]] ?? []).compactMap(LanguageModel.init)
        .filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
      guard !items.isEmpty else { throw Failure("Список моделей недоступен.") }
      return LanguageReply(text: "", model: "", models: items)
    }
    guard let choice = (json?["choices"] as? [[String:Any]])?.first,
      let message = choice["message"] as? [String:Any], let text = message["content"] as? String,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      ["stop",""].contains(choice["finish_reason"] as? String ?? "")
    else { throw Failure("Неполный ответ или неизвестный формат Chat Completions. Проверьте лимит контекста.") }
    return LanguageReply(text: text, model: json?["model"] as? String ?? "",
      tokens: (json?["usage"] as? [String:Any])?["total_tokens"] as? Int)
  }
}
