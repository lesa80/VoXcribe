import Foundation

enum SpeechModel: String, Codable, CaseIterable, Identifiable, Sendable {
  case giga
  case large = "whisper-large-v3"
  case turbo = "whisper"
  case vad
  var id: String { rawValue }
  var title: String {
    switch self {
    case .giga: return "GigaAM-v4"
    case .large: return "Whisper Large v3"
    case .turbo: return "Whisper Large v3 Turbo"
    case .vad: return "Silero VAD"
    }
  }
  var automatic: Bool { self == .giga || self == .vad }
  var isWhisper: Bool { self == .large || self == .turbo }
  var directory: String {
    switch self {
    case .giga: return "GigaAM"
    case .large: return "WhisperLargeV3"
    case .turbo: return "WhisperTurbo"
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
    case .vad: return ["Silero"]
    case .large, .turbo: return ["AudioEncoder", "MelSpectrogram", "TextDecoder"]
    }
  }
  var installed: Bool { isComplete(in: folder) }
  func isComplete(in dir: URL) -> Bool {
    var files = components.flatMap { name in
      ["coremldata.bin", "model.mil", "weights/weight.bin"].map { name + ".mlmodelc/" + $0 }
    }
    if isWhisper {
      files += [
        "tokenizer.json", "tokenizer_config.json", "config.json", "generation_config.json",
        "special_tokens_map.json", "added_tokens.json",
      ]
    }
    if self == .giga { files.append("tokens.json") }
    return files.allSatisfy { relative in
      let values = try? dir.appendingPathComponent(relative).resourceValues(forKeys: [
        .isRegularFileKey, .fileSizeKey,
      ])
      return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }
  }
}
