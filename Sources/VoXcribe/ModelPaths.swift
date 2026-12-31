import Foundation

enum SpeechModel: String, Codable, CaseIterable, Identifiable, Sendable {
  case giga
  case tiny = "tinyasr"
  case vad
  var id: String { rawValue }
  var title: String {
    switch self {
    case .giga: return "GigaAM-v4"
    case .tiny: return "TinyASR"
    case .vad: return "Silero VAD"
    }
  }
  var automatic: Bool { self == .giga || self == .vad }
  var directory: String {
    switch self {
    case .giga: return "GigaAM"
    case .tiny: return "TinyASR"
    case .vad: return "VAD"
    }
  }

  static var root: URL {
    URL.applicationSupportDirectory.appending(path: "VoXcribe/Models", directoryHint: .isDirectory)
  }
  var folder: URL { Self.root.appendingPathComponent(directory, isDirectory: true) }
  var components: [String] {
    switch self {
    case .giga: return ["Encoder", "DecoderStep", "JointStep"]
    case .tiny: return []
    case .vad: return ["Silero"]
    }
  }
  var installed: Bool { isComplete(in: folder) }
  func isComplete(in dir: URL) -> Bool {
    var files = components.flatMap { name in
      ["coremldata.bin", "model.mil", "weights/weight.bin"].map { name + ".mlmodelc/" + $0 }
    }
    if self == .tiny { files = ["en-ru-uk.tzf", "silero_vad.onnx"] }
    if self == .giga { files.append("tokens.json") }
    return files.allSatisfy { relative in
      let values = try? dir.appendingPathComponent(relative).resourceValues(forKeys: [
        .isRegularFileKey, .fileSizeKey,
      ])
      return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }
  }
}

extension SpeechModel {
  static let recognizers: [Self] = [.giga, .tiny]

  func recognitionLanguage(defaults: UserDefaults = .standard) -> String {
    switch self {
    case .tiny:
      let saved = defaults.string(forKey: "tinyLanguage") ?? "ru"
      return ["ru", "uk", "en"].contains(saved) ? saved : "ru"
    case .giga, .vad: return "ru"
    }
  }

  static func afterRecording(defaults: UserDefaults = .standard, fallback: Self) -> Set<Self> {
    let initial: Set<Self> = [fallback == .vad ? .giga : fallback]
    guard let saved = defaults.stringArray(forKey: "afterRecordingModels") else { return initial }
    let supported = Set(saved.compactMap(Self.init(rawValue:))).intersection(recognizers)
    // Preserve a deliberately empty selection. Migrate a retired engine to an available one.
    return supported.isEmpty && !saved.isEmpty ? initial : supported
  }

  static func saveAfterRecording(_ models: Set<Self>, defaults: UserDefaults = .standard) {
    defaults.set(recognizers.filter(models.contains).map(\.rawValue), forKey: "afterRecordingModels")
  }
}
