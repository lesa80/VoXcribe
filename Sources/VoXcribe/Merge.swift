import Foundation

enum Merge {
  /// Decode one track at a time. Missing sources occupy silence on the shared timeline.
  static func save(_ files: [URL], in directory: URL) async throws -> URL {
    guard files.count >= 2 else { throw Failure("Выберите минимум две записи.") }
    try RecordingFolder.prepare(directory)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    var outputs = [Int: PCMTrack]()
    var meetingNames = [Int: String]()
    var offset: Int64 = 0
    for file in files {
      try Task.checkCancellation()
      let media = try await Media(file)
      var sources = media.tracks.filter { Export.labels.contains($0.label) }
      if media.isMeeting {
        sources = media.tracks.filter { $0.label != MeetingLabel.mix }
      } else if sources.isEmpty {
        sources = Array(media.tracks.prefix(1))
      }
      var seen = Set<Int>()
      for source in sources {
        let index: Int
        if media.isMeeting {
          index =
            meetingNames.first(where: { $0.value == source.label })?.key ?? (meetingNames.count + 2)
          meetingNames[index] = source.label
        } else {
          index = source.label == Export.labels[1] ? 1 : 0
        }
        guard seen.insert(index).inserted else { continue }
        if outputs[index] == nil {
          outputs[index] = try PCMTrack(temp.appendingPathComponent("\(index).pcm"))
        }
        let reader = try PCMReader(media, source, sampleRate: 48000)
        var cursor = offset
        while let samples = try await reader.packet() {
          try Task.checkCancellation()
          let data = samples.withUnsafeBytes { Data($0) }
          try outputs[index]?.append(data, at: Double(cursor) / 48000)
          cursor += Int64(samples.count)
        }
        guard cursor > offset else { throw Failure("В записи нет звука.") }
      }
      offset += Int64((media.duration * 48000).rounded())
    }
    for output in outputs.values { try output.finish() }
    try String(offset).write(
      to: temp.appendingPathComponent("frames"), atomically: true, encoding: .utf8)
    if !meetingNames.isEmpty {
      for i in 0...1 where outputs[i] != nil {
        meetingNames[i] = MeetingLabel.prefix + Export.labels[i]
      }
      try MeetingManifest(names: meetingNames, mix: true).persist(temp)
    }
    return try await Export(
      folder: temp,
      destination: .automatic(Date(), directory: directory, prefix: "Объединённая запись")
    ).save()
  }
}
