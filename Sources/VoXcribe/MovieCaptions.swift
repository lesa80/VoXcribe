import AVFoundation
import Foundation

// Text comes from the saved TXT, including corrections. The paired archive supplies
// time ranges and track IDs, never deleted text or the review-mode diff.
struct MovieCaptions {
  struct Line {
    let start: Int
    let end: Int
    let track: Int?
    let speaker: String
    let text: String
    var words = [TranscriptDocument.Word]()
    func highlight(_ ms: Int, mode: String?, names: Bool = false) -> NSRange? {
      guard mode != "Выкл.", start <= ms, ms < end else { return nil }
      let offset = display(names:names).utf16.count - text.utf16.count
      if mode == "Фраза" || words.isEmpty { return NSRange(location:offset,length:text.utf16.count) }
      let t = Double(ms)/1000
      guard let word = words.first(where: { $0.start <= t && t < $0.end }) else { return nil }
      return NSRange(location:offset+word.range.location,length:word.range.length)
    }
    func display(names: Bool) -> String { names && !speaker.isEmpty ? speaker + " — " + text : text }
  }

  struct Span {
    let start: Int
    let end: Int
    let lines: [Line]
    func text(names: Bool) -> String { lines.map { $0.display(names: names) }.joined(separator: "\n") }
  }

  let messages: [Line]  // One timed transcript row per chat bubble.
  let lines: [Line]     // Short cues for burned, embedded and SRT subtitles.
  let spans: [Span]
  let files: [RecordingTrash.File]
  static let empty = MovieCaptions(lines: [], files: [])

  static func load(_ url: URL, media: Media) async throws -> Self {
    let file = try RecordingTrash.File(url)
    let text = try String(contentsOf: url, encoding: .utf8)
    let json = try? RecordingTrash.File(TranscriptArchive.sidecar(url))
    let archive = TranscriptArchive.read(url, text: text, duration: media.duration)
    let labels = media.tracks.map { media.label(for: $0) }
    let doc = TranscriptDocument(archive: archive, text: text, labels: labels, review: false)
    var messages = [Line](), lines = [Line]()
    for row in doc.rows {
      try Task.checkCancellation()
      guard let time = row.time, time.isFinite, time >= 0, time < media.duration else { continue }
      let start = Int((time * 1000).rounded())
      let stop = min(media.duration, row.cues.map(\.end).max() ?? time + 4)
      let end = Int((stop * 1000).rounded())
      let words = row.clean.split(whereSeparator: \.isWhitespace)
      guard !words.isEmpty, end > start else { continue }
      let name = row.track.flatMap { labels.indices.contains($0) ? labels[$0] : nil } ?? row.label
      let timed = row.cues.flatMap(\.words)
      // The document uses absolute UTF-16 offsets. Keep the original row, including
      // whitespace, and rebase the highlights before splitting subtitle cues.
      let messageWords = timed.map { word in
        TranscriptDocument.Word(start: word.start, end: word.end,
          range: NSRange(location: word.range.location - row.body.location, length: word.range.length))
      }
      messages.append(Line(start: start, end: end, track: row.track, speaker: name,
        text: row.clean, words: messageWords))

      // Only subtitles have a reading-length limit.
      var pieces = [(text:String, words:[TranscriptDocument.Word])]()
      var piece = "", marks = [TranscriptDocument.Word]()
      for word in words {
        let original = NSRange(word.startIndex..<word.endIndex,in:row.clean)
        let range = NSRange(location:original.location+row.body.location,length:original.length)
        let cue = timed.first { NSIntersectionRange($0.range,range).length > 0 }
        if !piece.isEmpty && piece.count+word.count >= 68 {
          pieces.append((piece, marks))
          piece = ""; marks = []
        }
        if !piece.isEmpty { piece += " " }
        var pos = piece.utf16.count
        for character in word {
          if piece.count >= 70 {
            pieces.append((piece, marks)); piece = ""; marks = []; pos = 0
          }
          piece.append(character)
        }
        if let cue {
          marks.append(.init(start:cue.start, end:cue.end,
            range:NSRange(location:pos,length:piece.utf16.count-pos)))
        }
      }
      if !piece.isEmpty { pieces.append((piece,marks)) }
      var a = start
      for (i,part) in pieces.enumerated() {
        let next = i+1
        let boundary = next < pieces.count ? pieces[next].words.first?.start : nil
        let guess = start + (end-start)*next/pieces.count
        let b = min(end,max(a+1,boundary.map { Int(($0*1000).rounded()) } ?? guess))
        if b > a {
          lines.append(Line(start:a,end:b,track:row.track,speaker:name,text:part.text,words:part.words))
        }
        a = b
      }
    }
    try file.validate()
    try json?.validate()
    return Self(lines: lines.sorted { $0.start < $1.start }, messages: messages.sorted { $0.start < $1.start },
      files: [file] + [json].compactMap { $0 })
  }

  // A timed-text track has one sample at a time. Preserve simultaneous voices
  // by splitting at both kinds of boundary, including empty samples for pauses.
  init(lines: [Line], messages: [Line]? = nil, files: [RecordingTrash.File]) {
    self.messages = messages ?? lines
    self.lines = lines
    self.files = files
    var active = [Line](), result = [Span](), next = 0, last = 0
    let bounds = Set(lines.flatMap { [$0.start, $0.end] }).sorted()
    for boundary in bounds {
      if boundary > last { result.append(Span(start: last, end: boundary, lines: active)) }
      active.removeAll { $0.end <= boundary }
      while next < lines.count && lines[next].start == boundary {
        active.append(lines[next])
        next += 1
      }
      last = boundary
    }
    spans = result
  }

  func selected(_ choice: MovieSelection) -> Self {
    switch choice.sound {
    case .all: return self
    case .backup: return .empty
    case .individual:
      func included(_ line: Line) -> Bool { line.track.map(choice.voices.contains) == true }
      return Self(lines: lines.filter(included), messages: messages.filter(included), files: files)
    }
  }

  func active(at ms: Int) -> [Line] {
    var low = 0, high = spans.count
    while low < high {
      let mid = (low + high) / 2
      if spans[mid].end <= ms { low = mid + 1 } else { high = mid }
    }
    return spans.indices.contains(low) && spans[low].start <= ms ? spans[low].lines : []
  }

  func history(at ms: Int) -> ArraySlice<Line> {
    var low = 0, high = messages.count
    while low < high {
      let mid = (low + high) / 2
      if messages[mid].start <= ms { low = mid + 1 } else { high = mid }
    }
    return messages[..<low]
  }

  func recent(at ms: Int, holdSeconds: Int) -> [Line] {
    history(at: ms).suffix(3).filter { ms - $0.end < holdSeconds * 1000 }
  }

  func srt(names: Bool) -> String {
    func stamp(_ ms: Int) -> String {
      String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
    var result = "", number = 0
    for span in spans where !span.lines.isEmpty {
      number += 1
      result += "\(number)\n\(stamp(span.start)) --> \(stamp(span.end))\n\(span.text(names: names))\n\n"
    }
    return result
  }
}

enum MovieTimedText {
  static func format() throws -> CMFormatDescription {
    // ISO/IEC 14496-17 tx3g sample entry. Bottom centre, white, transparent
    // background, default box, font 1 in the trailing font table (ftab).
    let bytes: [UInt8] = [
      0,0,0,64, 116,120,51,103, 0,0,0,0,0,0,0,1,
      0,0,0,0, 1,255, 0,0,0,0, 0,0,0,0,0,0,0,0,
      0,0,0,0,0,1,0,24,255,255,255,255,
      0,0,0,18, 102,116,97,98, 0,1, 0,1,5] + Array("Arial".utf8)
    var description: CMFormatDescription?
    guard CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(allocator: nil,
      bigEndianTextDescriptionData: bytes, size: bytes.count, flavor: nil,
      mediaType: kCMMediaType_Subtitle, formatDescriptionOut: &description) == noErr,
      let description else { throw Failure("Не удалось создать формат субтитров.") }
    return description
  }

  static func sample(_ span: MovieCaptions.Span, names: Bool, format: CMFormatDescription) throws -> CMSampleBuffer {
    let text = Array(span.text(names: names).utf8)
    guard text.count <= UInt16.max else { throw Failure("Слишком длинная строка субтитров.") }
    let data = [UInt8(text.count >> 8), UInt8(text.count & 255)] + text
    var block: CMBlockBuffer?
    var size = data.count
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: Int64(span.end - span.start), timescale: 1000),
      presentationTimeStamp: CMTime(value: Int64(span.start), timescale: 1000), decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
      blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
      blockBufferOut: &block) == noErr, let block,
      CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block,
        offsetIntoDestination: 0, dataLength: size) == noErr,
      CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
      let sample else { throw Failure("Не удалось добавить строку субтитров.") }
    return sample
  }
}
