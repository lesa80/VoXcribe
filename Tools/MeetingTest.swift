import Foundation

enum MeetingTest {
  static func run(in folder: URL) async throws {
    // A video-only meeting still needs a companion timeline. Never overwrite an orphaned MP4.
    let silent = try Recorder(destination: folder)
    defer { try? FileManager.default.removeItem(at: silent.folder) }
    try silent.setMeeting(names: [:], mix: true, int16: true)
    try silent.close()
    try "48000".write(to: silent.folder.appending(path: "frames"), atomically: true, encoding: .utf8)
    let part = "001 Вкладка.jitsi.mp4"
    let sentinel = Data("test".utf8)
    try sentinel.write(to: silent.folder.appendingPathComponent(part))
    let target = Export.Destination.automatic(Date(), directory: folder, prefix: "Video")
    let existing = Export.videoURL(for: try target.resolve(), suffix: part)
    try Data("keep".utf8).write(to: existing)
    let output = try await Export(folder: silent.folder, destination: target).save()
    let companion = Export.videoURL(for: output, suffix: part)
    let silentMedia = try await Media(output)
    guard output.lastPathComponent.hasSuffix(" (2).m4a"), abs(silentMedia.duration - 1) < 0.1,
      try Data(contentsOf: existing) == Data("keep".utf8), try Data(contentsOf: companion) == sentinel
    else { throw Failure("Ошибка экспорта видео без звука") }
    print("PASS video without audio and safe MP4 naming")
    let rec = try Recorder(destination: folder)
    defer { try? FileManager.default.removeItem(at: rec.folder) }
    let names = [
      1: MeetingLabel.backup, 2: "Jitsi · Вы", 3: "Jitsi · Анна", 4: "Jitsi · Иван",
      5: "Jitsi · Ольга",
    ]
    try rec.setMeeting(names: names, mix: true)
    func sound(_ frequency: Double, _ count: Int) -> Data {
      let frames = (0..<count).map {
        Float(sin(Double($0) * frequency * 2 * Double.pi / 48000) * 0.16)
      }
      return frames.withUnsafeBytes { Data($0) }
    }
    try sound(1777, 96000).write(to: rec.folder.appending(path: "1.pcm"))
    try rec.appendMeeting(2, pcm: sound(220, 96000), at: 0)
    try rec.appendMeeting(3, pcm: sound(440, 48000), at: 0)
    try rec.appendMeeting(4, pcm: sound(880, 48000), at: 1)
    try rec.close()
    try "96000".write(to: rec.folder.appending(path: "frames"), atomically: true, encoding: .utf8)
    let destination = Export.Destination.automatic(Date(), directory: folder, prefix: "Jitsi")
    let orphan = Export.journalURL(for: try destination.resolve())
    let json = Data(#"{"test":true}"#.utf8)
    try Data("keep".utf8).write(to: orphan)
    try json.write(to: rec.folder.appendingPathComponent(Export.journalFile))
    let url = try await Export(folder: rec.folder, destination: destination).save()
    guard url.lastPathComponent.hasSuffix(" (2).m4a"),
      try Data(contentsOf: orphan) == Data("keep".utf8),
      try Data(contentsOf: Export.journalURL(for: url)) == json
    else { throw Failure("Ошибка выбора имени для метаданных Jitsi") }
    let media = try await Media(url)
    guard
      media.tracks.map(\.label) == [
        MeetingLabel.mix, names[2]!, names[3]!, names[4]!, names[5]!, MeetingLabel.backup,
      ],
      media.defaultIDs == [1, 2, 3, 4], media.label(for: media.tracks[2]) == "Анна",
      abs(media.duration - 2) < 0.1
    else { throw Failure("Неверные имена, длина или выбор дорожек конференции") }
    func energy(_ track: Int, _ hz: Double, _ offset: Int) async throws -> Double {
      let reader = try PCMReader(media, media.tracks[track], sampleRate: 48000)
      var samples = [Float]()
      while let block = try await reader.packet() { samples += block }
      var x = 0.0
      var y = 0.0
      for i in offset..<(offset + 24000) {
        let t = Double(i) * 2 * Double.pi * hz / 48000
        x += Double(samples[i]) * cos(t)
        y += Double(samples[i]) * sin(t)
      }
      return hypot(x, y) / 12000
    }
    guard try await energy(0, 440, 12000) > 0.09, try await energy(0, 1777, 12000) < 0.01,
      try await energy(5, 1777, 12000) > 0.09, try await energy(3, 880, 12000) < 0.01,
      try await energy(3, 880, 60000) > 0.09
    else { throw Failure("Ошибка раздельной записи или синхронизации") }
    let edit = try await EditAudio.load(url)
    let timeline = EditTimeline(frames: edit.frames)
    let copy = try await edit.save(
      timeline, range: 0..<timeline.count, omitted: [1, 4], includeMix: false)
    let result = try await Media(copy)
    guard result.tracks.map(\.label) == [names[2]!, names[4]!, names[5]!],
      result.defaultIDs == [0, 1, 2]
    else {
      throw Failure("Ошибка выбора дорожек для копии")
    }
    let choices = try await Merge.inspect([url, copy])
    precondition(choices.count == 3)
    let merged = try await Media(Merge.save([url, copy], in: folder, joining: Set(choices.map(\.id))))
    guard merged.defaultIDs.count == 4, merged.tracks.count == 6, abs(merged.duration - 4) < 0.2
    else { throw Failure("Ошибка объединения встреч") }
    print("Jitsi: 6 дорожек, 4 имени, резерв вне микса и ASR, синхронизация и копия проверены")
  }
}
