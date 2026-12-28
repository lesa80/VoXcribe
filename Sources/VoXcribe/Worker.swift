import Foundation
import WhisperKit

struct Message: Codable {
  var progress: Double?
  var chunk: Chunk?
  var error: String?
  var done: Bool?
  func send() throws {
    var d = try JSONEncoder().encode(self)
    d.append(10)
    try FileHandle.standardOutput.write(contentsOf: d)
  }
}
func worker(_ args: [String]) async throws {
  let models = WorkerModels()
  if args[1] == "--asr-server" {
    while let line = readLine() {
      do {
        let request = try JSONDecoder().decode([String].self, from: Data(line.utf8))
        try await models.recognize(request)
      } catch {
        try Message(error: error.localizedDescription, done: true).send()
      }
    }
  } else {
    try await models.recognize(args)
  }
}

private final class WorkerModels {
  private var whisper: WhisperKit?
  private var giga: GigaAM?
  private var loaded: SpeechModel?
  private var detector: Silero?
  private func prepare(_ model: SpeechModel) async throws {
    if loaded != model {
      loaded = nil
      giga = nil
      whisper = nil
      if model != .giga {
        let dir = model.folder
        whisper = try await WhisperKit(
          WhisperKitConfig(
            modelFolder: dir.path, tokenizerFolder: dir, verbose: false, load: true,
            download: false))
        giga = nil
      } else {
        giga = try GigaAM(folder: model.folder)
        whisper = nil
      }
      loaded = model
    }
  }

  // Live frames use the same private, line-delimited pipe as file recognition.
  // No temporary audio files and no network transport.
  private func live(_ args: [String]) async throws {
    guard args.count == 5, let model = SpeechModel(rawValue: args[2]), model != .vad, model.installed,
          let bytes = Data(base64Encoded: args[4]), bytes.count <= 16 * 16000 * 4,
          bytes.count % 4 == 0 else { throw Failure("Неверный фрагмент речи.") }
    try await prepare(model)
    var pcm = [Float](repeating: 0, count: bytes.count / 4)
    _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
    var text = ""
    if pcm.count >= 320 {
      if let giga {
        text = try autoreleasepool { try giga.transcribe(pcm) }
      } else if let whisper {
        let options = DecodingOptions(language: args[3] == "auto" ? nil : args[3], temperatureFallbackCount: 0,
          detectLanguage: args[3] == "auto", skipSpecialTokens: true, wordTimestamps: false)
        let results: [TranscriptionResult] = try await whisper.transcribe(audioArray: pcm, decodeOptions: options)
        text = results.map(\.text).joined(separator: " ")
      }
    }
    try Message(chunk: Chunk(time: 0, track: nil, label: "", text: text), done: true).send()
  }

  func recognize(_ args: [String]) async throws {
    if args.count == 5 && args[1] == "--live" { return try await live(args) }
    guard args.count == 6 || args.count == 7 else {
      throw Failure("Ошибка запуска распознавания.")
    }
    let media = try await Media(URL(fileURLWithPath: args[2]))
    let ids = Set(args[3].split(separator: ",").compactMap { Int($0) })
    let tracks = media.tracks.filter { ids.contains($0.id) }
    guard !tracks.isEmpty else { throw Failure("Нет выбранных дорожек.") }
    guard let model = SpeechModel(rawValue: args[4]), model != .vad, model.installed else {
      throw Failure("Модель недоступна. Проверьте её в настройках транскрибации.")
    }
    try await prepare(model)
    let skipSilence = args.last == "vad"
    if skipSilence && detector == nil && SpeechModel.vad.installed {
      detector = try? Silero(url: SpeechModel.vad.folder.appendingPathComponent("Silero.mlmodelc"))
    }
    let options = DecodingOptions(
      language: args[5] == "auto" ? nil : args[5], temperatureFallbackCount: 1,
      detectLanguage: args[5] == "auto", skipSpecialTokens: true, wordTimestamps: true)
    try Message(progress: 0).send()
    for (i, tr) in tracks.enumerated() {
      let reader = try PCMReader(media, tr)
      let label = media.label(for: tr)
      while let (origin, input) = try await reader.next() {
        var windows = [SpeechWindow]()
        if input.contains(where: { abs($0) > 0.0005 }) {
          let ranges = skipSilence ? (try? detector?.intervals(input)) : nil
          for range in ranges ?? [input.indices] {
            if windows.isEmpty { windows.append(SpeechWindow()) }
            // Keep interior pauses for Whisper. Removing them can collapse repeated
            // phrases, and decoding each island would run the full encoder repeatedly.
            if whisper != nil, let last = ranges?.last {
              windows[0].append(input, range: range.lowerBound..<last.upperBound, origin: origin)
              break
            }
            windows[0].append(input, range: range, origin: origin)
          }
        }
        for window in windows {
          let pcm = window.samples
          let length = Double(pcm.count) / 16000
          func emit(_ start: Double, _ end: Double, _ text: String, _ words: [Chunk.Word] = [])
            throws
          {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let time = min(length, max(0, start))
            let aligned = words.compactMap { w -> Chunk.Word? in
              let a = max(time, w.time)
              let b = min(length, end, w.end)
              let value = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
              guard b > a, !value.isEmpty else { return nil }
              return Chunk.Word(time: window.time(a), end: window.time(b, end: true), text: value)
            }
            try Message(
              chunk: Chunk(
                time: window.time(time), end: window.time(min(length, max(time, end)), end: true),
                track: tr.id, label: label,
                text: clean, words: aligned.isEmpty ? nil : aligned)
            ).send()
          }
          if pcm.count >= 320 {
            if let giga {
              for phrase in try autoreleasepool(invoking: { try giga.phrases(pcm) }) {
                try emit(
                  phrase.start, phrase.end, phrase.text,
                  phrase.words.map {
                    Chunk.Word(time: $0.start, end: $0.end, text: $0.text)
                  })
              }
            }
            if let whisper {
              let results: [TranscriptionResult] = try await whisper.transcribe(
                audioArray: pcm, decodeOptions: options)
              for result in results {
                if result.segments.isEmpty { try emit(0, length, result.text) }
                for segment in result.segments {
                  try emit(
                    Double(segment.start), Double(segment.end), segment.text,
                    (segment.words ?? []).map {
                      Chunk.Word(time: Double($0.start), end: Double($0.end), text: $0.word)
                    })
                }
              }
            }
          }
        }
        try Message(
          progress: (Double(i) + min(1, (origin + Double(input.count) / 16000) / media.duration))
            / Double(tracks.count)
        ).send()
      }
    }
    try Message(done: true).send()
  }
}
