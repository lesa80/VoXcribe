import Foundation

@main struct DurationTest {
  static func now() -> Double { ProcessInfo.processInfo.systemUptime }
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(
      UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let tone = (0..<48000).map { Float(sin(2.0 * Double.pi * 440 * Double($0) / 48000.0) * 0.1) }
    let chunk = tone.withUnsafeBytes { Data($0) }
    try textBench()
    for n in [2, 10] {
      var names = [1: MeetingLabel.backup]
      for i in 1...(n + 1) {
        if i > 1 { names[i] = "Jitsi · Test \(i)" }
        let file = dir.appendingPathComponent("\(i).pcm")
        try Data().write(to: file)
        let out = try FileHandle(forWritingTo: file)
        for j in 0..<60 where i == 1 || (j % n) == (i - 2) {
          try out.seek(toOffset: UInt64(j * chunk.count))
          try out.write(contentsOf: chunk)
        }
        try out.close()
      }
      try MeetingManifest(names: names, mix: true).persist(dir)
      let url = dir.appendingPathComponent("sample\(n).m4a")
      let t = now()
      _ = try await Export(folder: dir, destination: .chosen(url)).save()
      let b = now()
      let edit = try await EditAudio.load(url)
      let c = now()
      let timeline = EditTimeline(frames: edit.frames)
      let copy = try await edit.save(timeline, range: 0..<edit.frames)
      let d = now()
      let media = try await Media(copy)
      precondition(media.tracks.count == n + 2 && abs(media.duration - 60) < 0.05)
      precondition(edit.channels.reduce(0) { $0 + $1.peaks.count * 4 } <= (n + 1) * 24004)
      print(
        n, "participants + backup + mix; export(s)", b - t, "load(s)", c - b, "copy(s)", d - c,
        "peak bytes", edit.channels.reduce(0) { $0 + $1.peaks.count * 4 }, "channels",
        media.tracks.count, "duration", media.duration)
    }
  }
}

func textBench() throws {

  let labels = (0..<10).map { "Участник \($0)" }
  let words = "Давайте обсудим план работ на следующую неделю и согласуем сроки".components(
    separatedBy: " ")
  for count in [120, 1080, 2160] {
    var segments = [Chunk]()
    for i in 0..<count {
      let t = Double(i) * 5.0
      var ws = [Chunk.Word]()
      for (j, word) in words.enumerated() {
        let st = t + Double(j) * 0.45
        ws.append(Chunk.Word(time: st, end: st + 0.38, text: word))
      }
      segments.append(
        Chunk(
          time: t, end: t + 4.6, track: i % 10, label: labels[i % 10],
          text: words.joined(separator: " "), words: ws))
    }
    let archive = TranscriptArchive(
      engine: "bench", duration: Double(count) * 5, segments: segments)
    let edited = String(archive.original.dropLast()) + " завтра.\n"
    let initial = TranscriptDocument(
      archive: archive, text: archive.original, labels: labels, review: false)
    for mode in 0..<4 {
      var times = [Double]()
      for _ in 0..<6 {
        autoreleasepool {
          let start = ProcessInfo.processInfo.systemUptime
          let doc = TranscriptDocument(
            archive: archive, text: mode == 0 ? archive.original : edited, labels: labels,
            review: mode >= 2, previous: mode == 3 ? initial : nil,
            replacement: mode == 3
              ? (initial.rows.last!.sourceBody!, initial.rows.last!.clean + " завтра.") : nil)
          precondition(doc.rows.count == count)
          if mode == 3 { precondition(doc.reused == count - 1) }
          times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
      }
      print(
        "rows", count, "mode", mode, "median ms excluding warmup",
        String(format: "%.2f", times.dropFirst().sorted()[2]))
    }
  }

}
