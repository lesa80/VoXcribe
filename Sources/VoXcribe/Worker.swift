import Foundation

struct Message: Codable {
  var progress: Double?
  var chunk: Chunk?
  var error: String?
  var done: Bool?
  var commits: [Chunk]?
  var hasDraftUpdate: Bool?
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
  private var giga: GigaAM?
  private var tiny: TinyRecognizer?
  private var loaded: SpeechModel?
  private var detector: Silero?
  private func prepare(_ model: SpeechModel) throws {
    guard loaded != model else { return }
    loaded = nil
    giga = nil
    tiny = nil
    switch model {
    case .tiny: tiny = try TinyRecognizer(folder: model.folder)
    case .giga: giga = try GigaAM(folder: model.folder)
    case .vad: throw Failure("Выберите модель распознавания.")
    }
    loaded = model
  }

  // Live frames use the same private, line-delimited pipe as file recognition.
  // No temporary audio files and no network transport.
  private func live(_ args: [String]) throws {
    guard args.count == 5 || args.count == 8, let model = SpeechModel(rawValue: args[2]), model != .vad, model.installed,
          let bytes = Data(base64Encoded: args[4]), bytes.count <= 16 * 16000 * 4,
          bytes.count % 4 == 0 else { throw Failure("Неверный фрагмент речи.") }
    try prepare(model)
    var pcm = [Float](repeating: 0, count: bytes.count / 4)
    _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
    if let tiny {
      guard args.count == 8, let track = Int(args[5]) else { throw Failure("Не указана дорожка TinyASR.") }
      return try tiny.live(pcm, track: track, language: args[3], economy: args[6] == "eco", finish: args[7] == "finish")
    }
    guard let giga else { throw Failure("Движок не загружен.") }
    let text = pcm.count >= 320 ? try autoreleasepool { try giga.transcribe(pcm) } : ""
    try Message(chunk: Chunk(time: 0, track: nil, label: "", text: text), done: true).send()
  }

  func recognize(_ args: [String]) async throws {
    if args.count >= 2 && args[1] == "--live" { return try live(args) }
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
    try prepare(model)
    let skipSilence = tiny == nil && args.last == "vad"
    if skipSilence && detector == nil && SpeechModel.vad.installed {
      detector = try? Silero(url: SpeechModel.vad.folder.appendingPathComponent("Silero.mlmodelc"))
    }
    try Message(progress: 0).send()
    for (i, tr) in tracks.enumerated() {
      let reader = try PCMReader(media, tr)
      let label = media.label(for: tr)
      if let tiny {
        try await tiny.file(reader, track: tr.id, label: label, language: args[5]) { end in
          try Message(progress: (Double(i) + min(1, end / media.duration)) / Double(tracks.count)).send()
        }
        continue
      }
      guard let giga else { throw Failure("Движок не загружен.") }
      while let (origin, input) = try await reader.next() {
        var window = SpeechWindow()
        if input.contains(where: { abs($0) > 0.0005 }) {
          let ranges = skipSilence ? (try? detector?.intervals(input)) : nil
          for range in ranges ?? [input.indices] {
            window.append(input, range: range, origin: origin)
          }
        }
        let pcm = window.samples
        if pcm.count >= 320 {
          let length = Double(pcm.count) / 16000
          for phrase in try autoreleasepool(invoking: { try giga.phrases(pcm) }) {
            let clean = phrase.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let time = min(length, max(0, phrase.start))
            let aligned = phrase.words.compactMap { w -> Chunk.Word? in
              let a = max(time, w.start)
              let b = min(length, phrase.end, w.end)
              let value = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
              guard b > a, !value.isEmpty else { return nil }
              return Chunk.Word(time: window.time(a), end: window.time(b, end: true), text: value)
            }
            try Message(
              chunk: Chunk(
                time: window.time(time), end: window.time(min(length, max(time, phrase.end)), end: true),
                track: tr.id, label: label,
                text: clean, words: aligned.isEmpty ? nil : aligned)
            ).send()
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
