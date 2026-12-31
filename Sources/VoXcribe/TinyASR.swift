import Foundation
import CTinyASR

// This object lives only in the isolated recognition worker. Requests are serial.
final class TinyRecognizer {
  private let models: OpaquePointer
  private var streams: [Int: OpaquePointer] = [:]

  init(folder: URL) throws {
    var error = [CChar](repeating: 0, count: 1024)
    guard let models = tinyasr_load_file(folder.appendingPathComponent("en-ru-uk.tzf").path,
      folder.appendingPathComponent("silero_vad.onnx").path, &error, 1024) else {
      throw Failure("TinyASR · " + String(cString: error))
    }
    self.models = models
    tinyasr_set_threads(models, 4)
  }

  deinit {
    for stream in streams.values { tinyasr_session_free(stream) }
    tinyasr_free(models)
  }

  private struct Word: Decodable {
    let text: String
    let start: Double
    let end: Double
    let join: Bool?
  }

  private struct Event: Decodable {
    let type: String
    let words: [Word]?
    let open: [Word]?
    let tail: [Word]?
  }

  private func chunk(_ words: [Word], offset: Double = 0, track: Int? = nil, label: String = "") -> Chunk? {
    guard let first = words.first, let last = words.last else { return nil }
    var text = ""
    for word in words {
      if !text.isEmpty && word.join != true { text += " " }
      text += word.text
    }
    let aligned = words.map { Chunk.Word(time: offset + $0.start, end: offset + $0.end, text: $0.text) }
    return Chunk(time: offset + first.start, end: offset + last.end, track: track,
                 label: label, text: text, words: aligned)
  }

  func live(_ pcm: [Float], track: Int, language: String, economy: Bool, finish: Bool) throws {
    if streams[track] == nil {
      var error = [CChar](repeating: 0, count: 1024)
      guard let stream = tinyasr_session_new(models, language, nil, 4, economy ? 1 : 0, &error, 1024)
      else { throw Failure("TinyASR · " + String(cString: error)) }
      streams[track] = stream
    }
    guard let stream = streams[track] else { throw Failure("Нет потока TinyASR.") }
    defer {
      if finish {
        streams[track] = nil
        tinyasr_session_free(stream)
      }
    }
    let json = finish ? tinyasr_session_finish(stream) : tinyasr_session_push(stream, pcm, pcm.count)
    guard let json else { throw Failure("TinyASR не обработал звук.") }
    let events = try JSONDecoder().decode([Event].self, from: Data(String(cString: json).utf8))
    var reply = Message(done: true)
    var final = [Chunk]()
    for event in events {
      if event.type == "commit", let line = chunk(event.words ?? []) {
        final.append(line)
        reply.chunk = nil
      } else if event.type == "partial" {
        reply.chunk = chunk((event.open ?? []) + (event.tail ?? []))
        reply.hasDraftUpdate = true
      }
    }
    reply.commits = final
    try reply.send()
  }

  // One continuous file decoder per track. Keep context and silence across PCMReader windows.
  func file(_ reader: PCMReader, track: Int, label: String, language: String,
            progress: (Double) throws -> Void) async throws {
    var error = [CChar](repeating: 0, count: 1024)
    guard let file = tinyasr_file_new(models, language, 4, &error, 1024)
    else { throw Failure("TinyASR · " + String(cString: error)) }
    defer { tinyasr_file_free(file) }
    var offset: Double?
    func drain() throws {
      while let json = tinyasr_file_next(file) {
        let words = try JSONDecoder().decode([Word].self, from: Data(String(cString: json).utf8))
        if let line = chunk(words, offset: offset ?? 0, track: track, label: label) {
          try Message(chunk: line).send()
        }
      }
    }
    while let (origin, input) = try await reader.next() {
      if offset == nil { offset = origin }
      tinyasr_file_push(file, input, input.count)
      try drain()
      try progress(origin + Double(input.count) / 16000)
    }
    tinyasr_file_finish(file)
    try drain()
  }
}
