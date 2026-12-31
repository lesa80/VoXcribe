import AVFoundation
import Foundation

enum MovieTest {
  private static func preferences() {
    let domain = "movie-test-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    var value = MoviePreferences(layout: .inset, height: 720, fps: 5)
    value.style.overlay = .chat
    value.style.subtitles = .embedded
    value.style.chatPlacement = .right
    value.style.chatWidth = 0.15
    value.style.chatOverlap = 0.37
    value.style.title.enabled = true
    value.style.title.position = CGPoint(x: 0.75, y: 0.05)
    value.style.title.transparency = 0.43
    value.save(to: defaults)
    precondition(MoviePreferences.load(from: defaults) == value)
    value.style.title.format = MovieTitleFormat(automatic: false, width: 0.26, scale: 1.4,
      overflow: .truncate, lines: 3, cut: .middle, icon: false, date: false, time: true)
    for invalid in [MovieTitleFormat(width: 0.14), MovieTitleFormat(scale: 1.51), MovieTitleFormat(lines: 4)] {
      var broken = value
      broken.style.title.format = invalid
      broken.save(to: defaults)
      precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    }
    value.style.holdSeconds = 9
    value.style.scale = 0.4
    value.style.transparency = 0.8
    value.style.position = CGPoint(x: 0.4, y: 0.65)
    value.style.names = false
    value.style.wave = false
    value.style.separate = true
    value.style.encoding = MovieEncoding(codec: .hevc, preset: .manual, audioKbps: 64, manualKbps: 900)
    value.save(to: defaults)
    var restored = MoviePreferences.load(from: UserDefaults(suiteName: domain)!)
    precondition(restored == value)
    var choice = MovieSelection(order: [3, 1], enabled: [3], excluded: [7],
      sound: .individual, voices: [4])
    restored.apply(to: &choice)
    precondition(choice.layout == .inset && choice.height == 720 && choice.fps == 5)
    precondition(choice.order == [3, 1] && choice.enabled == [3] && choice.excluded == [7])
    precondition(choice.sound == .individual && choice.voices == [4])
    var hidden = restored.availableStyle(hasText: false)
    precondition(hidden.overlay == .off && hidden.subtitles == .off)
    hidden.encoding = MovieEncoding()
    restored.updateStyle(hidden, hasText: false)
    value.style.encoding = MovieEncoding()
    precondition(restored == value)
    restored.style.chatOverlap = 1.01
    restored.save(to: defaults)
    precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    // Pre-overlap archives have no overlap field. Preserve all their other choices.
    value.style.chatOverlap = 0
    value.style.title = .init()
    value.save(to: defaults)
    restored = MoviePreferences.load(from: defaults)
    precondition(restored == value && restored.style.chatOverlap == 0)
    precondition(!restored.style.title.enabled)
    restored.style.title.position.x = -1
    restored.save(to: defaults)
    precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    restored = value
    restored.style.scale = 0
    restored.save(to: defaults)
    precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    defaults.set(Data([0xff]), forKey: MoviePreferences.key)
    precondition(MoviePreferences.load(from: defaults) == MoviePreferences())
    print("PASS portable movie preferences, text fallback and validation")
  }

  private static func encoding() {
    var settings = MovieEncoding()
    precondition(settings.videoKbps(height: 1080, fps: 5) == 1200)
    precondition(settings.estimatedBytes(duration: 5540, height: 1080, fps: 5, audioTracks: 1) == 897_480_000)
    precondition(settings.estimatedBytes(duration: 5540, height: 1080, fps: 5, audioTracks: 3) == 1_030_440_000)
    for height in [720, 1080] {
      for fps in [5, 15, 30] {
        for codec in MovieEncoding.Codec.allCases {
          settings.codec = codec
          var previous = 0
          for mode in [MovieEncoding.Preset.compact, .balanced, .high] {
            settings.preset = mode
            let kbps = settings.videoKbps(height: height, fps: fps)
            precondition(kbps > previous && MovieEncoding.manualRange.contains(kbps))
            previous = kbps
          }
          settings.preset = .manual
          settings.manualKbps = 1700
          precondition(settings.videoKbps(height: height, fps: fps) == 1700)
        }
      }
    }
    print("PASS bitrate presets, manual rate and per-track size estimates")
  }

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


  private static func verifyReplacement(_ movie: MovieComposition, in dir: URL) async throws {
    let fm = FileManager.default
    let url = dir.appendingPathComponent("Замена.mp4")
    let srt = dir.appendingPathComponent("Замена.srt")
    let initial = Data("previous".utf8)
    try initial.write(to: url)
    try initial.write(to: srt)
    let before = try Set(fm.contentsOfDirectory(atPath: dir.path))
    let original = try RecordingTrash.File(url)
    let oldText = try RecordingTrash.File(srt)
    let approved = try MovieExport.afterSavePanel(movie, at: url) { _ in
      preconditionFailure("Нельзя спрашивать про SRT при встроенных субтитрах")
    }!
    precondition(approved == [original])
    let cancelled = Task {
      try await MovieExport.save(movie, to: url, replacing: approved) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      try await cancelled.value
      preconditionFailure("Отмена замены проигнорирована")
    } catch is CancellationError {}
    try original.validate()
    try await MovieExport.save(movie, to: url, replacing: approved) { _ in }
    let saved = try await Media(url)
    precondition(abs(saved.duration - movie.duration) < 0.1)
    try oldText.validate()
    let input = movie.inputs.first { $0.id.pathExtension == "mp4" }!
    do {
      try await MovieExport.save(movie, to: input.id, replacing: [input]) { _ in }
      preconditionFailure("Нельзя заменить исходное видео")
    } catch is Failure {}
    try input.validate()

    var pair = movie
    pair.presentation.style.subtitles = .srt
    let current = try RecordingTrash.File(url)
    let denied = try MovieExport.afterSavePanel(pair, at: url) { target in
      precondition(target == srt)
      return false
    }
    precondition(denied == nil)
    try current.validate()
    try oldText.validate()
    let both = try MovieExport.afterSavePanel(pair, at: url) { $0 == srt }!
    precondition(both == [current, oldText])
    // Simulate another application saving to the same name during rendering.
    let external = Data("a different video".utf8)
    do {
      try await MovieExport.save(pair, to: url, replacing: both) { percent in
        if percent < 100 && (try? current.validate()) != nil {
          try? external.write(to: url, options: .atomic)
        }
      }
      preconditionFailure("Изменённый MP4 был перезаписан")
    } catch is Failure {}
    let untouched = try Data(contentsOf: url)
    let restored = try Data(contentsOf: srt)
    precondition(untouched == external && restored == initial)
    try oldText.validate()
    // A new MP4 created during export is not covered by consent to replace only SRT.
    try fm.removeItem(at: url)
    let justText = try MovieExport.afterSavePanel(pair, at: url) { $0 == srt }!
    precondition(justText == [oldText])
    do {
      try await MovieExport.save(pair, to: url, replacing: justText) { percent in
        if percent < 100 { try? external.write(to: url, options: .withoutOverwriting) }
      }
      preconditionFailure("Новый MP4 был перезаписан без подтверждения")
    } catch {}
    let late = try Data(contentsOf: url)
    let rolledBack = try Data(contentsOf: srt)
    precondition(late == external && rolledBack == initial)
    let retry = try MovieExport.afterSavePanel(pair, at: url) { $0 == srt }!
    try await MovieExport.save(pair, to: url, replacing: retry) { _ in }
    let finalMovie = try await Media(url)
    let finalText = try String(contentsOf: srt, encoding: .utf8)
    precondition(abs(finalMovie.duration - movie.duration) < 0.1 && finalText.contains("Привет!"))
    let after = try Set(fm.contentsOfDirectory(atPath: dir.path))
    precondition(before == after)
    print("PASS MP4 replacement, cancellation, source protection, SRT consent, rollback and retry")
  }

  private static func verifyHeading(_ project: MovieProject, _ original: MovieComposition, in dir: URL) async throws {
    let fallback = try MovieProject.recordingHeading(dir.appendingPathComponent("2026-04-17 09-43-11 Статус.m4a"),
      journal: Data("{}".utf8))
    precondition(fallback.name == "Статус" && fallback.date.hasPrefix("17.04.2026") && fallback.date.hasSuffix("09:43"))
    let suite = "movie-title-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let audio = project.audioFile
    let another = dir.appendingPathComponent("Другая запись.m4a")
    try Data("A".utf8).write(to: another)
    let second = try RecordingTrash.File(another)
    func restored(_ file: RecordingTrash.File) -> MovieTitleOverride {
      .load(for: file, original: "Исходное", from: UserDefaults(suiteName: suite)!)
    }
    var label = restored(audio)
    label.enabled = true
    label.text = "Тема встречи"
    label.save(for: audio, to: defaults)
    precondition(restored(audio) == label && !restored(second).enabled)
    var other = restored(second)
    other.enabled = true
    other.text = "Вторая тема"
    other.save(for: second, to: defaults)
    label.enabled = false
    label.save(for: audio, to: defaults)
    precondition(restored(second) == other && restored(audio) == label)
    try Data("B".utf8).write(to: another, options: .atomic)
    let replacement = try RecordingTrash.File(another)
    precondition(!restored(replacement).enabled)
    MovieTitleOverride.remove([audio.id], from: defaults)
    precondition(restored(audio).text == "Исходное")
    print("PASS per-recording titles, drafts, file replacement and removal")
    let title = project.heading
    precondition(title.name == "План запуска" && title.date.hasPrefix("24.12.2026"))
    var view = MoviePresentation(heading: title)
    precondition(view.preview(at: 0, cc: false) == nil)
    view.style.title.enabled = true
    view.style.title.transparency = 0.4
    let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 5120,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: MoviePresentation.bitmap)!
    view.draw(in: ctx, size: CGSize(width: 1280, height: 720), seconds: 0)
    let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
    precondition(abs(Int(data[(50 * 1280 + 81) * 4 + 3]) - 153) <= 1)
    precondition(data[(670 * 1280 + 40) * 4 + 3] == 0)
    view.style.title.position = CGPoint(x: 1, y: 1)
    view.style.title.transparency = 0
    var movie = original
    movie.presentation = view
    let output = dir.appendingPathComponent("Плашка.mp4")
    try await MovieExport.save(movie, to: output) { _ in }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let frame = try await generator.image(at: CMTime(value: 6, timescale: 5)).image
    ctx.draw(frame, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
    let bottom = data[(670 * 1280 + 1253) * 4 + 2], top = data[(50 * 1280 + 1253) * 4 + 2]
    precondition(bottom < 100 && top > 180, "Red levels below and above: \(bottom), \(top)")
    let long = MovieHeading(name: String(repeating: "Тема ", count: 80), date: title.date)
    var style = MovieStyle()
    let short = title.layout(style).bounds
    let wrapped = long.layout(style).bounds
    precondition(short.width < wrapped.width && wrapped.width <= 0.40 && short.height < wrapped.height)
    style.title.format.lines = 3
    precondition(long.layout(style).bounds.height > wrapped.height)
    style.title.format.overflow = .truncate
    var samples = Set<Data>()
    for cut in MovieTitleFormat.Cut.allCases {
      style.title.format.cut = cut
      let image = long.layout(style).image!
      samples.insert(image.dataProvider!.data! as Data)
    }
    precondition(samples.count == 3)
    style.title.format.overflow = .shrink
    style.title.format.date = false
    style.title.format.time = false
    let withIcon = title.layout(style).bounds
    style.title.format.icon = false
    precondition(title.layout(style).bounds.width < withIcon.width)
    precondition(long.layout(style).bounds.height < title.layout(style).bounds.height)
    style.title.format.automatic = false
    style.title.format.width = 1
    style.title.transparency = 1
    let clear = title.layout(style)
    precondition(clear.bounds.width == 1)
    let pixels = clear.image!.dataProvider!.data! as Data
    precondition(pixels[3] == 0 && stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] == 255 })
    style.title = .init()
    style.title.position = CGPoint(x: 0.5, y: 0.5)
    let origin = title.layout(style).bounds
    for left in [true, false] {
      style.title = MovieHeading.resize(style, from: origin, left: left, delta: left ? -0.1 : 0.1)
      let changed = title.layout(style).bounds
      precondition(!style.title.format.automatic && abs(changed.width - origin.width - 0.1) < 0.001)
      precondition(abs(left ? changed.maxX - origin.maxX : changed.minX - origin.minX) < 0.001)
    }
    view.style.overlay = .chat
    view.style.chatWidth = 0.25
    view.style.chatOverlap = 1
    for side in [MovieStyle.ChatPlacement.left, .right] {
      view.style.chatPlacement = side
      for x in [0.0, 0.5, 1.0] {
        view.style.title.position = CGPoint(x: x, y: 1 - x)
        let rect = long.layout(view.style).bounds
        precondition(rect.minY > 0 && rect.maxY < 1)
        precondition(side == .left ? rect.minX > 0.25 : rect.maxX < 0.75)
      }
    }
    print("PASS title metadata, fallback, alpha, positioning and standalone MP4 badge")
  }

  private static func verifyChat(_ project: MovieProject, _ original: MovieComposition, _ content: MoviePresentation, in dir: URL) async throws {
    var movie = original, view = content
    view.extraTracks = []
    view.style.subtitles = .off
    view.style.holdSeconds = 0
    view.style.scale = 1
    precondition(view.preview(at: 2.2, cc: false)?.bounds == nil)
    view.style.holdSeconds = 1
    precondition(view.preview(at: 2.2, cc: false)?.bounds != nil)
    let size = CGSize(width: 1280, height: 720)
    view.style.holdSeconds = 0
    precondition(MovieStyle.scaleRange == 0.4...1 && MovieStyle.chatWidthRange == 0.1...0.25)
    precondition(view.style.chatWidth == 0.2 && view.style.videoRect(in: size).size == size)
    for side in [MovieStyle.ChatPlacement.left, .right] {
      view.style.chatPlacement = side
      view.style.chatWidth = side == .left ? 0.10 : 0.25
      view.style.scale = side == .left ? 1.0 : 0.40
      let rect = view.style.videoRect(in: size)
      precondition(abs(rect.width / size.width - (1 - view.style.chatWidth)) < 0.0001)
      precondition(abs(rect.width / rect.height - 16.0 / 9) < 0.0001)
      let panel = view.preview(at: 90, cc: false)!.bounds!
      let left = side == .left
      precondition(left ? panel.maxX <= rect.minX / size.width : panel.minX >= rect.maxX / size.width)
      precondition(view.preview(at: 0.2, cc: false)?.bounds == nil)
      precondition(view.preview(at: 0.9, cc: false)!.bounds!.height < panel.height)
      if !left {
        var choice = project.initial
        choice.height = 1080
        choice.fps = 5
        movie = try await MovieComposition.build(project, choice)
      }
      for overlap in [0.0, 0.5, 1.0] {
        view.style.chatOverlap = overlap
        let reserved = view.style.chatWidth * (1 - overlap)
        let video = view.style.videoRect(in: size)
        precondition(abs(video.width / size.width - (1 - reserved)) < 0.0001)
        precondition(abs(video.width / video.height - 16.0 / 9) < 0.0001)
        precondition(abs(video.minX - (left ? size.width * reserved : 0)) < 0.0001)
        precondition(view.preview(at: 90, cc: false)!.bounds! == panel)
        movie.presentation = view
        let output = dir.appendingPathComponent("Чат \(side.rawValue) \(overlap).mp4")
        try await MovieExport.save(movie, to: output) { _ in }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: CMTime(value: 6, timescale: 5)).image
        precondition(frame.width == (left ? 1280 : 1920) && frame.height == (left ? 720 : 1080))
        let ctx = CGContext(data: nil, width: 128, height: 72, bitsPerComponent: 8, bytesPerRow: 512,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: 128, height: 72))
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        func red(_ x: Int, _ y: Int) -> UInt8 { data[(128 * y + x) * 4] }
        // The red landscape test clip must occupy the opposite side, with dark letterboxing.
        let edge = Int((128 * reserved).rounded())
        let inside = left ? edge + 2 : 128 - edge - 3
        let outside = left ? edge - 3 : 128 - edge + 2
        precondition(red(inside, 30) > 180 && red(64, 36) > 180)
        if overlap < 1 {
          precondition(red(outside, 30) < 100 && red(64, 0) < 100 && red(64, 71) < 100)
        } else {
          precondition(red(64, 1) > 180 && red(64, 70) > 180)
        }
      }
      view.style.chatOverlap = 0
    }
    let lines = (0..<50).map {
      MovieCaptions.Line(start: $0 * 1000, end: $0 * 1000 + 800, track: 1, speaker: "Тест", text: "Фраза")
    }
    view.style.scale = 1
    view.captions = MovieCaptions(lines: lines, files: [])
    let four = view.preview(at: 3.5, cc: false)!.bounds!
    let full = view.preview(at: 100, cc: false)!.bounds!
    precondition(four.height > 0.58 && full.height > four.height && full.minY > 0 && full.maxY < 1)
    view.style.scale = 0.4
    precondition(view.preview(at: 3.5, cc: false)!.bounds!.height < four.height)
    let long = MovieCaptions.Line(start: 0, end: 5000, track: project.voices[0].id,
      speaker: "Длинное имя участника", text: String(repeating: "Ш", count: 70))
    view.captions = MovieCaptions(lines: [long], files: [])
    for percent in 10...25 {
      view.style.chatWidth = Double(percent) / 100
      for scale in [0.4, 1.0] {
        view.style.scale = scale
        let card = view.preview(at: 1, cc: false)!.bounds!
        precondition(card.minX >= 1 - view.style.chatWidth && card.maxX <= 1)
        precondition(card.minY >= 0 && card.maxY <= 1)
      }
    }
    view.style.chatOverlap = 0.75
    view.style.chatPlacement = .over
    precondition(view.style.videoRect(in: size).size == size)
    view.style.chatPlacement = .left
    view.style.overlay = .speakers
    precondition(view.style.videoRect(in: size) == CGRect(origin: .zero, size: size))
    print("PASS chat timing, history, seeking and both MP4 side panels at 0%, 50% and 100% overlap")
  }

  private static func normalizedChat(_ project: MovieProject, in dir: URL) async throws {
    let url = dir.appendingPathComponent("Нормализованный чат.txt")
    let a = project.voices[0], b = project.voices[1]
    let body = "📌  " + String(repeating: "Это одна длинная реплика. ", count: 9) + "Итог."
    let parts = [
      Chunk(time: 0.1, end: 0.4, track: b.id, label: "Анна", text: "Начало"),
      Chunk(time: 0.5, end: 2, track: a.id, label: "Иван", text: body, words: [
        .init(time: 0.5, end: 0.6, text: "Это"), .init(time: 1.8, end: 2, text: "Итог")])]
    var archive = TranscriptArchive(engine: "test", duration: project.media.duration, segments: parts)
    archive.aligned = parts
    archive.alignedText = archive.original
    try archive.save(archive.original, to: url)
    let captions = try await MovieCaptions.load(url, media: project.media)
    precondition(captions.messages.count == 2 && captions.lines.count > 3)
    precondition(captions.lines.allSatisfy { $0.text.count <= 70 })
    precondition(captions.history(at: 1900).map(\.text) == ["Начало", body])
    precondition(captions.history(at: 499).map(\.text) == ["Начало"])
    for ms in [500, 1100, 1900, 2999] {
      precondition(captions.recent(at: ms, holdSeconds: 1).last?.text == body)
    }
    precondition(captions.recent(at: 3000, holdSeconds: 1).isEmpty)
    let message = captions.messages[1]
    let mark = message.highlight(1900, mode: "Слово")!
    precondition((body as NSString).substring(with: mark) == "Итог")
    precondition(message.highlight(1100, mode: "Слово") == nil)
    precondition(message.highlight(1100, mode: "Фраза")?.length == body.utf16.count)
    var choice = project.initial
    choice.sound = .individual
    choice.voices = [a.id]
    let selected = captions.selected(choice)
    precondition(selected.messages.map(\.text) == [body] && selected.lines.count == captions.lines.count - 1)
    var view = MoviePresentation(captions: selected)
    view.style.overlay = .chat
    view.style.highlight = "Слово"
    for placement in MovieStyle.ChatPlacement.allCases {
      view.style.chatPlacement = placement
      view.style.chatWidth = 0.10
      for scale in [0.4, 1.0] {
        view.style.scale = scale
        let card = view.preview(at: 1.9, cc: false)!.bounds!
        precondition(card == view.preview(at: 0.55, cc: false)!.bounds!)
        precondition(card.minY >= 0 && card.maxY <= 1 && card.minX >= 0 && card.maxX <= 1)
      }
    }
    print("PASS full chat messages, subtitle boundaries, voice filtering and UTF-16 highlights")
  }

  private static func presentation(_ project: MovieProject, in dir: URL) async throws {
    try await normalizedChat(project, in: dir)
    let url = dir.appendingPathComponent("Версия.txt")
    let a = project.voices[0], b = project.voices[1]
    let parts = [
      Chunk(time: 0.3, end: 1.6, track: a.id, label: "Голос", text: "Удалено"),
      Chunk(time: 1, end: 2.1, track: b.id, label: "Собеседник", text: "Согласен!")]
    let archive = TranscriptArchive(engine: "test", duration: project.media.duration, segments: parts)
    try archive.save(archive.original.replacingOccurrences(of: "Удалено", with: "Привет!"), to: url)
    let captions = try await MovieCaptions.load(url, media: project.media)
    precondition(captions.active(at: 1200).count == 2 && captions.active(at: 2200).isEmpty)
    precondition(captions.recent(at: 500, holdSeconds: 0).count == 1)
    precondition(captions.recent(at: 1600, holdSeconds: 0).map(\.text) == ["Согласен!"])
    precondition(captions.recent(at: 2599, holdSeconds: 1).count == 2)
    precondition(captions.recent(at: 2600, holdSeconds: 1).count == 1)
    precondition(captions.recent(at: 3100, holdSeconds: 1).isEmpty)
    precondition(captions.history(at: 90000).count == 2 && captions.history(at: 999).count == 1)
    var choice = project.initial
    choice.sound = .individual
    choice.voices = [a.id]
    precondition(captions.selected(choice).lines.map(\.text) == ["Привет!"])
    precondition(!captions.srt(names: false).contains("Голос"))
    choice.sound = .all
    choice.height = 720
    choice.fps = 5
    var movie = try await MovieComposition.build(project, choice)
    let levels = try await MovieVoice.read(project.media, track: a)
    precondition(levels.speaking(30))
    let silence = MovieVoice(id: 0, name: "", levels: [UInt8](repeating: 0, count: 50))
    precondition(!silence.speaking(30))
    var view = MoviePresentation(voices: [levels], captions: captions, extraTracks: project.voices)
    view.style.subtitles = .embedded
    view.style.overlay = .speakers
    view.style.separate = true
    view.style.transparency = 0.35
    view.style.scale = 1.0
    let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 5120,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: MoviePresentation.bitmap)!
    let size = CGSize(width: 1280, height: 720)
    let rect = view.draw(in: context, size: size, seconds: 1)!
    precondition(rect.minX < 0.05 && rect.maxY < 1 && rect.minY > 0.8)
    let data = context.data!.assumingMemoryBound(to: UInt8.self)
    precondition(abs(Int(data[(650 * 1280 + 55) * 4 + 3]) - 166) < 3)
    view.style.position = CGPoint(x: 1, y: 0)
    view.style.scale = 0.4
    let small = view.draw(in: context, size: size, seconds: 1)!
    precondition(small.width < rect.width && small.maxX < 1 && small.minX > 0.5 && small.minY < 0.05)
    view.style.overlay = .chat
    let chat = view.draw(in: context, size: size, seconds: 1.2)!
    precondition(chat.height > small.height * 2)
    try await verifyHeading(project, movie, in: dir)
    try await verifyChat(project, movie, view, in: dir)
    movie.presentation = view
    let output = dir.appendingPathComponent("С дорожками.mp4")
    try await MovieExport.save(movie, to: output) { _ in }
    let result = try await Media(output)
    precondition(result.tracks.map(\.label) == ["Общий микс", "Голос", "Собеседник"])
    let subs = try await result.asset.loadTracks(withMediaType: .subtitle)
    precondition(subs.count == 1)
    let audioGroup = try await result.asset.loadMediaSelectionGroup(for: .audible)
    precondition(audioGroup?.options.count == 3 && audioGroup?.defaultOption == audioGroup?.options.first)
    let textGroup = try await result.asset.loadMediaSelectionGroup(for: .legible)
    // The player can also offer virtual forced-only and auto-transcribed options.
    let hasCaptions = textGroup?.options.contains {
      $0.displayName.contains("Расшифровка") && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
    }
    let enabled = try await subs[0].load(.isEnabled)
    precondition(!enabled && hasCaptions == true && textGroup?.allowsEmptySelection == true
      && textGroup?.defaultOption == nil)
    try await verifyFailure(movie, at: output)
    try await verifyReplacement(movie, in: dir)

    view.extraTracks = []
    view.style.overlay = .off
    view.style.subtitles = .srt
    movie.presentation = view
    let withFile = dir.appendingPathComponent("С текстом.mp4")
    let srt = dir.appendingPathComponent("С текстом.srt")
    try Data("original".utf8).write(to: srt)
    do {
      try await MovieExport.save(movie, to: withFile) { _ in }
      preconditionFailure("Нельзя затирать SRT")
    } catch is Failure {}
    let existing = try String(contentsOf: srt, encoding: .utf8)
    precondition(existing == "original" && !FileManager.default.fileExists(atPath: withFile.path))
    try FileManager.default.removeItem(at: srt)
    try await MovieExport.save(movie, to: withFile) { _ in }
    let exported = try String(contentsOf: srt, encoding: .utf8)
    precondition(exported.contains("Голос — Привет!") && exported.contains("Собеседник — Согласен!")
      && !exported.contains("Удалено") && exported.contains("00:00:01,000 --> 00:00:01,600"))
    view.style.subtitles = .burned
    view.style.overlay = .speakers
    movie.presentation = view
    let burned = dir.appendingPathComponent("В кадре.mp4")
    try await MovieExport.save(movie, to: burned) { _ in }
    let rendered = AVURLAsset(url: burned)
    let embedded = try await rendered.loadTracks(withMediaType: .subtitle)
    precondition(embedded.isEmpty)
    print("PASS movie overlays, opacity, scale, captions, multiple audio tracks and SRT")
  }

  private static func screenRecording(_ folder: URL) async throws {
    let fm = FileManager.default
    let work = folder.appendingPathComponent("Screen sources")
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    let out = folder.appendingPathComponent("Screen test.m4a")
    let tone = (0..<144000).map { Float(sin(Double($0) * 0.15)) * 0.2 }
    for id in 0...1 { try tone.withUnsafeBytes { Data($0) }.write(to: work.appendingPathComponent("\(id).pcm")) }
    var frame: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA,
      [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &frame)
    let buffer = frame!
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(CVPixelBufferGetBaseAddress(buffer), 180, CVPixelBufferGetBytesPerRow(buffer) * 180)
    CVPixelBufferUnlockBaseAddress(buffer, [])
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &description)
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: description!,
      sampleTiming: &timing, sampleBufferOut: &sample)
    var movie = ScreenMovie()
    for i in 0...1 {
      let encoder = try ScreenEncoder(url: work.appendingPathComponent("\(i).screen.mp4"),
        name: i == 0 ? "Дисплей" : "Окно", lane: "\(i)", zero: 0,
        size: CGSize(width: 320, height: 180), quality: ScreenQuality())
      let start = i == 0 ? 0.2 : 1.6
      try encoder.append(sample!, at: start)
      if i == 1 { try encoder.append(sample!, at: 2) }
      let clip = try await encoder.finish(at: start + 1)
      movie.videoClips.append(clip)
    }
    try JSONEncoder().encode(movie).write(to: work.appendingPathComponent(Export.screenFile))
    let audio = try await Export(folder: work, destination: .chosen(out)).save()
    let project = try await MovieProject.load(audio)
    precondition(project.lanes.count == 2 && project.voices.count == 2 && !project.media.isMeeting)
    precondition(project.soundTracks(project.initial).count == 1)
    precondition(project.parts.allSatisfy { abs(($0.interval?.range.upperBound ?? 0) - ($0.interval?.range.lowerBound ?? 0) - 1) < 0.09 })
    let ready = try await ScreenMovie.publish(audio)
    let asset = AVURLAsset(url: ready)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
    gen.requestedTimeToleranceAfter = gen.requestedTimeToleranceBefore
    for t in [0.5, 2.1] { _ = try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) }
    let result = try await Media(ready)
    precondition(result.tracks.count == 1 && abs(result.duration - 3) < 0.1)
    try await verifyImport(ready, in: folder)
    try await verifyMerge(audio, ready, in: folder)
    print("PASS local display/window MP4, static frame, source switch, sound, gaps and separate editing lanes")
  }

  private static func verifyImport(_ movie: URL, in folder: URL) async throws {
    let fm = FileManager.default
    let originalPlan = try await MediaImport.inspect(movie, bin: nil)
    let direct = try await MediaImport.prepare(originalPlan, in: folder) { _ in
      preconditionFailure("Native movie should not trigger FFmpeg")
    }
    let directProject = try await MovieProject.load(direct)
    precondition(direct != movie && directProject.parts.count == 1)
    let duplicate = try RecordingTrash.File(direct)
    precondition(!originalPlan.source.sameFile(as:duplicate) && fm.contentsEqual(atPath:movie.path,andPath:direct.path))
    _ = try await MovieComposition.build(directProject, directProject.initial)
    guard let bin = MediaImport.tools else {
      print("SKIP optional FFmpeg conversion (not installed)")
      return
    }
    let dir = folder.appendingPathComponent("Import")
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    let source = dir.appendingPathComponent("Тест '1' & 2.mkv")
    let existing = source.deletingPathExtension().appendingPathExtension("mp4")
    try Data("keep".utf8).write(to: existing)
    let process = Process()
    process.executableURL = bin.appendingPathComponent("ffmpeg")
    process.arguments = ["-nostdin", "-v", "error", "-i", movie.path,
      "-map", "0:v:0", "-map", "0:a:0", "-map", "0:a:0", "-c:v", "ffv1", "-c:a", "pcm_s16le", source.path]
    try process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0)
    let original = try RecordingTrash.File(source)
    do {
      _ = try await MediaImport.inspect(source, bin: nil)
      preconditionFailure("Accepted incompatible file without converter")
    } catch let error as Failure { precondition(error.localizedDescription.contains("FFmpeg")) }
    let plan = try await MediaImport.inspect(source)
    precondition(plan.audio == 2 && plan.video == 1 && !plan.native)
    let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    let cancelled = Task {
      try await MediaImport.prepare(plan, in: dir) { update in
        if update.seconds > 0 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    do {
      _ = try await cancelled.value
      preconditionFailure("Cancelled import returned a file")
    } catch is CancellationError {}
    let after = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    precondition(before == after)
    let converted = try await MediaImport.prepare(plan, in: dir) { _ in }
    try original.validate()
    let protected = try Data(contentsOf: existing)
    precondition(protected == Data("keep".utf8) && converted.lastPathComponent == "Тест '1' & 2 (2).mp4")
    let project = try await MovieProject.load(converted)
    precondition(project.voices.count == 2 && project.lanes.count == 1)
    precondition(abs(project.media.duration - directProject.media.duration) < 0.15)
    _ = try await MovieComposition.build(project, project.initial)
    var selection = plan
    selection.selected = [plan.streams.last!.id]
    let onlyAudio = try await MediaImport.prepare(selection, in: dir) { _ in }
    let audio = try await Media(onlyAudio)
    let videoCount = await MovieProject.videoCount(onlyAudio)
    precondition(onlyAudio.pathExtension == "m4a" && audio.tracks.count == 1 && videoCount == 0)
    selection.selected = [plan.streams.first!.id]
    let onlyVideo = try await MediaImport.prepare(selection, in: dir) { _ in }
    let silent = try await AVURLAsset(url: onlyVideo).loadTracks(withMediaType: .audio)
    precondition(silent.isEmpty && onlyVideo.pathExtension == "mp4")
    var native = try await MediaImport.inspect(converted)
    precondition(native.native && native.original)
    let copy = try await MediaImport.prepare(native, in: dir) { _ in preconditionFailure("Copy was converted") }
    precondition(copy != converted && fm.contentsEqual(atPath: converted.path, andPath: copy.path))
    native.selected.remove(native.streams.last!.id)
    let subset = try await MediaImport.prepare(native, in: dir) { _ in }
    let reduced = try await MovieProject.load(subset)
    precondition(reduced.voices.count == 1 && reduced.lanes.count == 1)
    selection.selected = []
    do {
      _ = try await MediaImport.prepare(selection, in: dir) { _ in }
      preconditionFailure("Empty selection was accepted")
    } catch is Failure {}
    print("PASS import preview, selection, audio-only, video-only, independent copy, cancellation and collision")
  }

  private static func verifyTrackChoices(_ dir: URL, video: URL) async throws {
    precondition(Merge.baseName("Анна_Иванова (1) (2)") == "Анна Иванова")
    precondition(Merge.baseName(" Анна   Иванова [10] ") == "Анна Иванова")
    precondition(Merge.baseName("Камера 2") == "Камера 2")
    precondition(Merge.baseName("Jitsi · Вы (2)") != "Jitsi · Вы")
    let person = "Jitsi · Анна Иванова"
    let alias = "Jitsi · анна_Иванова (1)"
    let first = dir.appendingPathComponent("Calls.m4a")
    let next = dir.appendingPathComponent("Later.m4a")
    let labels = [alias, person, "Jitsi · Борис", "Jitsi · Борис (2)"]
    _ = try await Export(folder: dir, destination: .chosen(first)).encode(
      labels: labels, frames: 96000, meeting: true, makeMix: true
    ) { range in
      let tone = range.map { Float(sin(Double($0) * 0.1)) * 0.15 }
      return [zip(range, tone).map { $0.0 > 60000 ? $0.1 : 0 },
        zip(range, tone).map { $0.0 < 36000 ? $0.1 : 0 }, tone, tone]
    }
    _ = try await Export(folder: dir, destination: .chosen(next)).encode(
      labels: ["Jitsi · Анна_Иванова (3)"], frames: 48000, meeting: true, makeMix: true
    ) { range in [range.map { Float(sin(Double($0) * 0.1)) * 0.15 }] }
    let clips = [VideoClip(suffix: "a.jitsi.mp4", source: .cameras, participant: "a",
      audioSeconds: 0, width: 320, height: 180, duration: 0.75),
      VideoClip(suffix: "b.jitsi.mp4", source: .cameras, participant: "b",
      audioSeconds: 1, width: 320, height: 180, duration: 0.75)]
    for clip in clips { try FileManager.default.copyItem(at: video, to: clip.file(for: first)) }
    let journal = VideoJournal(videoClips: clips, participantTracks: ["a": person, "b": alias])
    try JSONEncoder().encode(journal).write(to: Export.journalURL(for: first))
    let files = [first, next]
    let matches = try await Merge.inspect(files)
    guard matches.count == 2, let camera = matches.first(where: \.isVideo),
      let voice = matches.first(where: { !$0.isVideo }), voice.tracks.count == 3,
      voice.title == "Анна Иванова", camera.tracks.count == 2 else {
      throw Failure("Неверные совпадения дорожек \(matches.map { ($0.title, $0.tracks.count) })")
    }
    let separate = try await MovieProject.load(Merge.save(files, in: dir))
    precondition(separate.voices.count == 5 && separate.lanes.count == 2)
    let audioOnly = try await MovieProject.load(Merge.save(files, in: dir, joining: [voice.id]))
    precondition(audioOnly.lanes.count == 2 && audioOnly.voices.count == 3)
    precondition(audioOnly.lanes.allSatisfy { $0.participantTrack == audioOnly.voices[0].id })
    let reversed = try await Merge.inspect(files.reversed())
    precondition(Set(reversed.map(\.id)) == Set(matches.map(\.id)))
    let both = try await MovieProject.load(Merge.save(files, in: dir, joining: [voice.id, camera.id]))
    precondition(both.lanes.count == 1 && both.lanes[0].parts.count == 2)
    precondition(both.lanes[0].name == "Камера · Анна Иванова")
    precondition(both.voices.map(\.label) == [person, labels[2], labels[3]])
    precondition(both.lanes[0].participantTrack == both.voices[0].id)
    let reader = try PCMReader(both.media, both.voices[0], sampleRate: 48000)
    var samples = [Float]()
    while let packet = try await reader.packet() { samples += packet }
    for pos in [12000, 72000, 109000] {
      precondition(samples[pos..<(pos + 5000)].map { abs($0) }.max()! > 0.1)
    }
    precondition(samples[44000..<49000].allSatisfy { abs($0) < 0.001 })
    print("PASS matching numbered names, overlapping voices, partial choice, reordering, camera links and sound")
  }

  private static func verifyMerge(_ screen: URL, _ movie: URL, in folder: URL) async throws {
    let fm = FileManager.default
    let dir = folder.appendingPathComponent("Merge")
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    func audio(_ name: String, labels: [String], meeting: Bool = false) async throws -> URL {
      let url = dir.appendingPathComponent(name + ".m4a")
      return try await Export(folder: dir, destination: .chosen(url)).encode(
        labels: labels, frames: 48000, meeting: meeting, makeMix: meeting
      ) { range in
        labels.indices.map { i in
          range.map { Float(sin(Double($0) * 0.1)) * Float(i + 1) * 0.1 }
        }
      }
    }
    let plain = try await audio("Plain", labels: ["Микрофон", "Гость", "Гость"])
    let extra = try await audio("Extra", labels: ["Система"])
    let imported = try await audio("Imported", labels: ["Микс", "Комментарий"])
    let preserved = try await Media(Merge.save([imported, extra], in: dir))
    precondition(preserved.sourceTracks.map(\.label) == ["Микс (источник)", "Комментарий", "Система"])
    let joined = try await Merge.save([plain, extra], in: dir)
    let sound = try await Media(joined)
    precondition(sound.tracks.map(\.label) == ["Микс", "Микрофон", "Гость", "Гость", "Система"])
    precondition(sound.defaultIDs == [1, 2, 3, 4])
    let edit = try await EditAudio.load(joined)
    precondition(edit.channels.count == 4)
    for track in sound.sourceTracks {
      let reader = try PCMReader(sound, track, sampleRate: 48000)
      var samples = [Float]()
      while let packet = try await reader.packet() { samples += packet }
      let early = samples[12000..<24000].map { abs($0) }.max()!
      let late = samples[60000..<72000].map { abs($0) }.max()!
      precondition(abs(early - (track.id == 4 ? 0 : Float(track.id) * 0.1)) < 0.03)
      precondition(abs(late - (track.id == 4 ? 0.1 : 0)) < 0.03)
    }

    let person = MeetingLabel.prefix + "Гость"
    let meeting = try await audio("Meeting", labels: [person, MeetingLabel.backup], meeting: true)
    let clip = VideoClip(suffix: "1.jitsi.mp4", source: .cameras, participant: "0",
      audioSeconds: -0.1, width: 320, height: 180)
    let second = VideoClip(suffix: "2.jitsi.mp4", source: .screen, participant: "0",
      audioSeconds: 0.75, width: 320, height: 180)
    let journal = VideoJournal(videoClips: [clip, second], participantTracks: ["0": person])
    try JSONEncoder().encode(journal).write(to: Export.journalURL(for: meeting))
    let source = try MovieProject.videoClips(screen)[0].file(for: screen)
    try await verifyTrackChoices(dir, video: source)
    let firstFile = try clip.file(for: meeting), secondFile = try second.file(for: meeting)
    try fm.copyItem(at: source, to: firstFile)
    let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    do {
      _ = try await Merge.save([joined, meeting], in: dir)
      preconditionFailure("Missing video was silently dropped")
    } catch let error as Failure {
      precondition(error.localizedDescription.contains(secondFile.lastPathComponent))
    }
    let after = try fm.contentsOfDirectory(atPath: dir.path).sorted()
    precondition(before == after)
    try fm.copyItem(at: source, to: secondFile)
    let inputs = [joined, meeting, screen]
    let matches = try await Merge.inspect(inputs)
    precondition(Set(matches.map(\.title)) == ["Микрофон", "Система"])
    let result = try await Merge.saveProject(inputs, in: dir, joining: Set(matches.map(\.id)))
    precondition(result.videos.count == 4 && Set(result.videos).count == 4)
    let history = [result.audio.path: ([Export.videoJournal(for: result.audio)] + result.videos).map(\.path)]
    do {
      let out = dir.appendingPathComponent("Projects",isDirectory:true)
      try fm.createDirectory(at:out,withIntermediateDirectories:true)
      let media = try await Media(result.audio)
      let doc = dir.appendingPathComponent("past.artifact.md")
      try Data("Old".utf8).write(to:doc)
      let original = dir.appendingPathComponent("one.artifact.part.txt")
      let processed = dir.appendingPathComponent("two.txt")
      var text = TranscriptArchive(engine:"test",duration:media.duration,segments:[],original:"abc")
      try text.save("abc",to:original)
      text.parentFile = original.path
      text.aligned = [Chunk(time: 0, end: 0.2, track: 0, label: "A", text: "xyz")]
      text.alignedText = "xyz"
      text.versionName = "Нормализованная"
      try text.save("xyz",to:processed)
      let sidecar = TranscriptArchive.sidecar(processed)
      var legacy = try JSONSerialization.jsonObject(with:Data(contentsOf:sidecar)) as! [String:Any]
      legacy["normalization"] = Data("old".utf8).base64EncodedString()
      try JSONSerialization.data(withJSONObject:legacy).write(to:sidecar)
      let decoded = TranscriptArchive.read(processed,text:"xyz",duration:media.duration)
      let rewritten = try JSONSerialization.jsonObject(with:JSONEncoder().encode(decoded)) as! [String:Any]
      precondition(rewritten["normalization"] == nil && decoded.aligned?.first?.end == 0.2)
      let item = try ProjectMigration(file:result.audio,date:Date(),
        links:[Export.videoJournal(for:result.audio)] + result.videos + [original,processed,doc],
        personal:[:],pin:processed.path,defaults:.standard)
      var new = try await item.run(in:out,archive:true)
      let again = try await item.run(in:out,archive:true)
      precondition(again.info.id == new.info.id && new.info.versions.count == 2)
      let pinned = new.version(new.info.pinned)!
      let saved = TranscriptArchive.read(pinned,text:"xyz",duration:media.duration)
      let migrated = try JSONSerialization.jsonObject(with:Data(contentsOf:TranscriptArchive.sidecar(pinned))) as! [String:Any]
      precondition(migrated["normalization"] == nil && saved.alignedText == "xyz")
      precondition(saved.parentFile == new.info.versions.first!.id.uuidString)
      precondition(saved.revisedText() == "xyz" && saved.versionName == "Ранее обработанная")
      let copied = try await MovieProject.load(new.audio)
      precondition(copied.parts.count == 4 && copied.media.sourceTracks.count == 6)
      precondition(copied.parts.allSatisfy { $0.url.path.hasPrefix(new.root.path + "/Media/") })
      new.info.title = "Тест / 2"
      try new.write()
      let renamed = try new.destination()
      try fm.moveItem(at:new.root,to:renamed)
      var reopened = try ProjectFolder.open(renamed)
      precondition(reopened.info.id == again.info.id && reopened.info.title == new.info.title)
      precondition(fm.fileExists(atPath:reopened.audio.path) && fm.fileExists(atPath:result.audio.path))
      reopened.info.versions[0].file = "Transcripts/../one.txt"
      do { try reopened.write(); preconditionFailure("Accepted traversal") } catch is Failure {}
      try Data("changed".utf8).write(to:original)
      do { _ = try await item.run(in:out,archive:false); preconditionFailure("Ignored modified input") } catch is Failure {}
      print("PASS project migration, 4 videos, 6 audio tracks, legacy versions, pin, repeated migration, rename and input validation")
    }
    let plan = try RecordingTrash([plain, joined], history: history, merged: RecordingTrash.File(result.audio))
    let projectFiles = try RecordingTrash([result.audio], history: history)
    precondition(projectFiles.artifacts.count == 5)
    for path in [firstFile, secondFile, meeting, Export.journalURL(for: meeting)] { try fm.removeItem(at: path) }
    let project = try await MovieProject.load(result.audio)
    precondition(project.parts.map(\.url) == result.videos && project.lanes.count == 4)
    precondition(project.media.sourceTracks.count == 6 && project.voices.count == 5)
    let voice = project.voices.first { $0.label == person }!.id
    precondition(project.lanes.filter { $0.participantTrack == voice }.count == 2)
    precondition(abs(project.parts[0].sourceStart - 0.1) < 0.001)
    let expected = [2.0..<2.9, 2.75..<3.0, 3.2..<4.2, 4.6..<5.6]
    for (part, range) in zip(project.parts, expected) {
      let actual = part.interval!.range
      precondition(abs(actual.lowerBound - range.lowerBound) < 0.001)
      precondition(abs(actual.upperBound - range.upperBound) < 0.001)
    }
    let again = try await MovieProject.load(Merge.save([extra, result.audio, movie], in: dir))
    precondition(again.parts.count == 5 && again.parts.allSatisfy { $0.issue == nil })
    precondition(abs(again.parts[0].sourceStart - 0.1) < 0.001)
    precondition(abs(again.parts[1].interval!.range.upperBound - 4) < 0.001)
    precondition(again.parts.last!.interval!.range.lowerBound >= 6.999)
    precondition(again.media.tracks.filter { $0.label == "Гость" }.count == 2)
    try fm.removeItem(at: result.videos[0])
    let blocked = await plan.move(includeArtifacts: true) { _ in preconditionFailure("Unsafe cleanup") }
    precondition(!blocked.errors.isEmpty)
    print("PASS multitrack merge, duplicates, silence, copied Jitsi and screen clips, trim, re-merge and embedded MP4")
  }

  static func run(in folder: URL) async throws {
    try await screenRecording(folder)
    timeline()
    encoding()
    preferences()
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
      "startedAt": "2026-12-24T10:00:00Z",
      "events": [["state": ["room": ["subject": "План запуска", "name": "Комната"]]]],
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
      var movie = try await MovieComposition.build(project, choice)
      if index == 1 || index == 3 { movie.presentation.style.encoding.codec = .hevc }
      if index == 2 { movie.presentation.style.encoding.preset = .high }
      if index == 3 { movie.presentation.style.encoding.preset = .compact }
      if index == 4 {
        movie.presentation.style.encoding.preset = .manual
        movie.presentation.style.encoding.manualKbps = 900
      }
      movie.presentation.style.encoding.audioKbps = [64, 96, 128][index % 3]
      let duration = try await movie.asset.load(.duration)
      precondition(movie.video.instructions.last?.timeRange.end == duration)
      precondition(duration == movie.endTime)
      if index < 3 { try await verifyFrame(movie.asset, video: movie.video, layout: layout) }
      let dest = MovieExport.destination(for: audio)
      try await MovieExport.save(movie, to: dest) { _ in }
      let media = try await Media(dest)
      let track = try await media.asset.loadTracks(withMediaType: .video)[0]
      let (size, rate) = try await track.load(.naturalSize, .nominalFrameRate)
      let descriptions = try await track.load(.formatDescriptions)
      let codec = descriptions.first.map { CMFormatDescriptionGetMediaSubType($0) }
      precondition(codec == (index == 1 || index == 3 ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264))
      print("Movie", layout, media.duration, size, rate, movie.presentation.style.encoding.codec.rawValue)
      precondition(Int(size.height) == choice.height && abs(Double(rate) - Double(choice.fps)) < 0.2)
      precondition(media.tracks.count == 1 && abs(media.duration - project.media.duration) < 0.1)
      try await verifyFrame(media.asset, layout: layout)
      try await verifyAudio(media)
      precondition(MovieExport.destination(for: audio) != dest)
      if index == 0 { try await verifyFailure(movie, at: dest) }
    }
    try await presentation(project, in: dir)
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
