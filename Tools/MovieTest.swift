import AVFoundation
import Foundation

enum MovieTest {
  private static func timeline() {
    typealias Span = MovieTimeline.Interval
    var selection = MovieSelection(order: [0, 1, 2], enabled: [0, 1], voices: [])
    let spans = [
      Span(id: 0, lane: 0, range: 15..<55), Span(id: 1, lane: 0, range: 72..<84),
      Span(id: 2, lane: 1, range: 0..<60), Span(id: 3, lane: 1, range: 66..<90),
      Span(id: 4, lane: 2, range: 0..<90)]
    for layout in MovieLayout.allCases {
      selection.layout = layout
      let sample = MovieTimeline(spans, duration: 90, selection: selection)
      precondition(sample.gaps == [60..<66] && sample.missing == 6)
      precondition(sample.shots.allSatisfy { !$0.images.contains(4) })
      precondition(sample.shots.first { $0.range.contains(30) }?.images == (layout == .auto ? [0] : [0, 2]))
    }
    selection.enabled.insert(2)
    precondition(MovieTimeline(spans, duration: 90, selection: selection).gaps.isEmpty)
    let hour = MovieTimeline([
      Span(id: 1, lane: 0, range: 0.75..<3600),
      Span(id: 2, lane: 0, range: 1799..<1801),
      Span(id: 3, lane: 0, range: 1799..<1800)], duration: 3600, selection: selection)
    precondition(hour.shots.map(\.images) == [[], [1], [3], [2], [1]])
    precondition(hour.shots.map(\.range.lowerBound) == [0, 0.75, 1799, 1800, 1801])
  }

  private static func video(_ url: URL, portrait: Bool, color: CGColor) async throws {
    let w = portrait ? 180 : 320, h = portrait ? 320 : 180
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
    let sink = SampleSink(writer, input)
    try SampleSink.start(writer)
    let frame = try MovieCard.still(width: w, height: h, color: color, text: "")
    while try !sink.append(frame) { try await Task.sleep(nanoseconds: 1_000_000) }
    sink.finish()
    await writer.finishWriting()
    guard writer.status == .completed else { throw Failure("Не создан тестовый фрагмент.") }
  }

  private static func verifyAudio(_ media: Media) async throws {
    let reader = try PCMReader(media, media.tracks[0], sampleRate: 48000)
    var samples = [Float]()
    while samples.count < 24000, let packet = try await reader.packet() { samples += packet }
    precondition(samples.count >= 24000)
    // Correlate with each original tone, independent of AAC encoder delay.
    for i in 1...3 {
      var re = 0.0, im = 0.0
      for j in 4000..<24000 {
        let angle = Double(j * i) * 0.1
        re += Double(samples[j]) * cos(angle)
        im += Double(samples[j]) * sin(angle)
      }
      let amplitude = hypot(re, im) / 10000
      precondition(i == 2 ? amplitude > 0.05 : amplitude < 0.01)
    }
  }

  private static func verifyFrame(_ asset: AVAsset, video: AVVideoComposition? = nil,
    layout: MovieLayout) async throws {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.videoComposition = video
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    func frame(_ seconds: Double) async throws -> [UInt8] {
      let result = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60000))
      var data = [UInt8](repeating: 0, count: 64 * 36 * 4)
      data.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: 64, height: 36, bitsPerComponent: 8,
          bytesPerRow: 64 * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(result.image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
      }
      return data
    }
    let gap = try await frame(0.2)
    precondition(gap[0] < 100 && gap[1] < 100)
    let pixels = try await frame(1.2)
    precondition(pixels[4 * (18 * 64 + 16)] > 150)
    let point: Int = layout == .grid ? 18 * 64 + 48 : 29 * 64 + 52
    let green = pixels[4 * point + 1]
    precondition(layout == .auto ? green < 100 : green > 150)
    let tail = try await frame(2.8)
    precondition(tail[0] < 100 && tail[4 * (18 * 64 + 32)] > 150)
  }

  private static func verifyFailure(_ movie: MovieComposition, at url: URL) async throws {
    let fm = FileManager.default
    let dir = url.deletingLastPathComponent()
    let before = try Set(fm.contentsOfDirectory(atPath: dir.path))
    let previous = try RecordingTrash.File(url)
    if let capacity = try dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      .volumeAvailableCapacityForImportantUsage {
      do {
        try Export.checkSpace(dir, bytes: capacity + 1_000_000_000)
        preconditionFailure("Недостаточно места на диске")
      } catch is Failure {}
    }
    do {
      try await MovieExport.save(movie, to: url) { _ in }
      preconditionFailure("Перезапись существующего файла")
    } catch is Failure {}
    let cancelled = Task {
      try await MovieExport.save(movie, to: dir.appendingPathComponent("Отмена.mp4")) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      try await cancelled.value
      preconditionFailure("Отмена проигнорирована")
    } catch is CancellationError {}
    try previous.validate()
    for file in movie.inputs { try file.validate() }
    let after = try Set(fm.contentsOfDirectory(atPath: dir.path))
    precondition(before == after)
  }


  static func run(in folder: URL) async throws {
    timeline()
    let dir = folder.appendingPathComponent("Видео")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let names = [1: MeetingLabel.backup, 2: "Jitsi · Голос", 3: "Jitsi · Собеседник"]
    try MeetingManifest(names: names, mix: true).persist(dir)
    // A non-integral end on the old 60,000 Hz clock used to blank AVPlayerLayer.
    for i in 1...3 {
      let samples = (0..<143997).map { Float(sin(Double($0) * Double(i) * 0.1)) * 0.15 }
      try samples.withUnsafeBytes { Data($0) }.write(to: dir.appendingPathComponent("\(i).pcm"))
    }
    let audio = try await Export(folder: dir, destination: .chosen(dir.appendingPathComponent("Тест.m4a"))).save()
    let clips = [
      VideoClip(suffix: "001 Экран.jitsi.mp4", source: .screen, participant: "p", audioSeconds: 0.5, width: 320, height: 180),
      VideoClip(suffix: "002 Голос.jitsi.mp4", source: .speaker, participant: nil, audioSeconds: 1, width: 180, height: 320),
      VideoClip(suffix: "003 Экран.jitsi.mp4", source: .screen, participant: "p", audioSeconds: 2.25, width: 180, height: 320),
      VideoClip(suffix: "004 Камера.jitsi.mp4", source: .cameras, participant: "p", audioSeconds: 0, width: 1, height: 1),
      VideoClip(suffix: "005 Камера.jitsi.mp4", source: .cameras, participant: "q", audioSeconds: 0, width: 1, height: 1)]
    let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
    let green = CGColor(red: 0, green: 1, blue: 0, alpha: 1)
    for (index, clip) in clips.prefix(3).enumerated() {
      try await video(Export.videoURL(for: audio, suffix: clip.suffix), portrait: index > 0,
        color: index == 1 ? green : red)
    }
    let journal = Export.journalURL(for: audio)
    let json = try JSONSerialization.data(withJSONObject: [
      "videoClips": JSONSerialization.jsonObject(with: JSONEncoder().encode(clips)),
      "participantTracks": ["p": "Jitsi · Тест", "q": "Jitsi · Тест"]])
    try json.write(to: journal)
    let project = try await MovieProject.load(audio)
    precondition(project.lanes.count == 4 && project.lanes[0].parts.count == 2)
    precondition(project.initial.excluded == [3, 4])
    var choice = project.initial
    precondition(project.soundTracks(choice).map(\.label) == [MeetingLabel.mix])
    choice.sound = .backup
    precondition(project.soundTracks(choice).map(\.label) == [MeetingLabel.backup])
    choice.sound = .individual
    choice.voices = [project.voices[0].id]
    precondition(project.soundTracks(choice).map(\.label) == [names[2]!])
    for (index, layout) in (MovieLayout.allCases + MovieLayout.allCases).enumerated() {
      choice.layout = layout
      choice.fps = [5, 15, 30][index % 3]
      choice.height = index >= 3 ? 1080 : 720
      let movie = try await MovieComposition.build(project, choice)
      let duration = try await movie.asset.load(.duration)
      precondition(movie.video.instructions.last?.timeRange.end == duration)
      precondition(duration == movie.endTime)
      if index < 3 { try await verifyFrame(movie.asset, video: movie.video, layout: layout) }
      let dest = MovieExport.destination(for: audio)
      try await MovieExport.save(movie, to: dest) { _ in }
      let media = try await Media(dest)
      let track = try await media.asset.loadTracks(withMediaType: .video)[0]
      let (size, rate) = try await track.load(.naturalSize, .nominalFrameRate)
      print("Movie", layout, media.duration, size, rate)
      precondition(Int(size.height) == choice.height && abs(Double(rate) - Double(choice.fps)) < 0.2)
      precondition(media.tracks.count == 1 && abs(media.duration - project.media.duration) < 0.1)
      try await verifyFrame(media.asset, layout: layout)
      try await verifyAudio(media)
      precondition(MovieExport.destination(for: audio) != dest)
      if index == 0 { try await verifyFailure(movie, at: dest) }
    }
    let last = try await MovieComposition.build(project, choice)
    let removed = project.parts[0].url
    try FileManager.default.moveItem(at: removed, to: dir.appendingPathComponent("Скрыт.mp4"))
    let dest = MovieExport.destination(for: audio)
    do {
      try await MovieExport.save(last, to: dest) { _ in }
      preconditionFailure("Экспорт с потерянным файлом")
    } catch {
      precondition(error.localizedDescription.contains(removed.lastPathComponent))
      precondition(!FileManager.default.fileExists(atPath: dest.path))
    }
    try Data("invalid".utf8).write(to: removed)
    let repaired = try await MovieProject.load(audio)
    precondition(repaired.parts[0].issue != nil && repaired.initial.excluded.contains(0))
    print("PASS video timeline, gaps, participant IDs, layouts, sound selection and MP4 export")
  }
}
