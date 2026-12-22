import Foundation

// One request at a time. Keep Core ML compilation and inference isolated from
// the GUI, but reuse the child across adjacent jobs using the same model.
@MainActor final class Recognition {
  private final class Child: Sendable {
    let process = Process()
    let output = Pipe()
    let input = Pipe()
    let model: String
    init(_ model: String) throws {
      guard let binary = Bundle.main.executableURL else {
        throw Failure("Ошибка запуска распознавания.")
      }
      self.model = model
      process.executableURL = binary
      process.arguments = ["--asr-server"]
      process.standardOutput = output
      process.standardInput = input
      process.standardError = FileHandle.nullDevice
      try process.run()
    }
    func stop() {
      try? input.fileHandleForWriting.close()
      if process.isRunning { process.terminate() }
    }
  }
  private static var idle: Child?
  private static var timeout: Task<Void, Never>?
  private var child: Child?

  static func unload() {
    timeout?.cancel()
    timeout = nil
    idle?.stop()
    idle = nil
  }
  func start(
    _ media: Media, ids: Set<Int>, model: String, lang: String, vad: Bool,
    onProgress: @escaping (Double) -> Void,
    onFinish: @escaping (Result<TranscriptArchive, Error>) -> Void
  ) throws {
    let runner: Child
    if let cached = Self.idle, cached.model == model, cached.process.isRunning {
      Self.idle = nil
      Self.timeout?.cancel()
      runner = cached
    } else {
      Self.unload()
      runner = try Child(model)
    }
    child = runner
    let request = [
      "VoXcribe", "--asr", media.url.path, ids.sorted().map(String.init).joined(separator: ","),
      model, lang, vad ? "vad" : "full",
    ]
    let data = try JSONEncoder().encode(request) + Data([10])
    DispatchQueue.global(qos: .userInitiated).async {
      var chunks = [Chunk]()
      var buffer = Data()
      var done = false
      var problem: String?
      do {
        try runner.input.fileHandleForWriting.write(contentsOf: data)
        while !done {
          let bytes = runner.output.fileHandleForReading.availableData
          if bytes.isEmpty { break }
          buffer.append(bytes)
          while let newline = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: newline)
            if let event = try? JSONDecoder().decode(Message.self, from: line) {
              if let c = event.chunk { chunks.append(c) }
              if let p = event.progress { DispatchQueue.main.async { onProgress(p) } }
              if let e = event.error { problem = e }
              if event.done == true { done = true }
            }
            buffer.removeSubrange(...newline)
          }
        }
      } catch { problem = error.localizedDescription }
      let outcome: Result<TranscriptArchive, Error>
      if !done || problem != nil {
        outcome = .failure(
          Failure(problem ?? "Процесс распознавания завершился. Попробуйте снова."))
      } else if chunks.isEmpty {
        outcome = .failure(Failure("Речь не обнаружена. Проверьте выбранную дорожку."))
      } else {
        outcome = .success(
          TranscriptArchive(engine: model, duration: media.duration, segments: chunks))
      }
      let reusable = done && problem == nil
      DispatchQueue.main.async { [self] in
        guard child === runner else { return }
        child = nil
        if reusable && runner.process.isRunning {
          Self.idle = runner
          Self.timeout = Task {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            Self.unload()
          }
        } else {
          runner.stop()
        }
        onFinish(outcome)
      }
    }
  }
  func cancel() {
    child?.stop()
    child = nil
  }
}
