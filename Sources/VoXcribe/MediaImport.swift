import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaImport {
  static let extensions = ["webm", "mkv", "avi", "wmv", "asf", "flv", "m4v", "mpg", "mpeg", "ts",
                           "mts", "m2ts", "3gp", "ogv", "ogg", "opus", "wma", "mka", "vob", "mxf"]
  static var types: [UTType] {
    [.audio, .movie, .video] + extensions.compactMap { UTType(filenameExtension: $0) }
  }

  // GUI apps do not inherit the user's shell PATH. Never look for executables beside the input.
  static var tools: URL? {
    ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }.first { bin in
      ["ffmpeg", "ffprobe"].allSatisfy { FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent($0).path) }
    }
  }

  struct Progress {
    let seconds: Double
    let duration: Double?
    let video: Bool
  }

  struct Stream: Identifiable {
    let id: Int
    let video: Bool
    let title: String
    let detail: String
  }

  struct Plan {
    let source: RecordingTrash.File
    let duration: Double?
    let streams: [Stream]
    let native: Bool
    let bin: URL?
    var selected: Set<Int>
    var copyOriginal = false
    var tracks: [Stream] { streams.filter { selected.contains($0.id) } }
    var audio: Int { tracks.filter { !$0.video }.count }
    var video: Int { tracks.filter(\.video).count }
    var original: Bool { native && tracks.count == streams.count }
    var needsFolder: Bool { !original || copyOriginal }
    var format: String {
      original ? source.id.pathExtension.uppercased() : video > 0 ? "MP4" : "M4A"
    }
  }

  private struct Probe: Decodable {
    struct Entry: Decodable {
      struct Disposition: Decodable { let attached_pic: Int? }
      struct Tags: Decodable { let title, language: String? }
      let index: Int
      let codec_type, codec_name, sample_rate: String?
      let width, height, channels: Int?
      let disposition: Disposition?
      let tags: Tags?
    }
    struct Format: Decodable { let duration: String? }
    let streams: [Entry]
    let format: Format?
    var duration: Double? {
      guard let text = format?.duration, let d = Double(text), d.isFinite, d > 0, d < 1e10 else { return nil }
      return d
    }
    func tracks(labels: [String]) -> [Stream] {
      var audio = 0, video = 0
      return streams.compactMap { entry in
        let picture = entry.codec_type == "video"
        guard (picture && entry.disposition?.attached_pic != 1) || entry.codec_type == "audio" else { return nil }
        if picture { video += 1 } else { audio += 1 }
        let fallback = picture ? "Видео \(video)" : "Звук \(audio)"
        var title = entry.tags?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title.isEmpty && !picture && labels.indices.contains(audio - 1) { title = labels[audio - 1] }
        var parts = [String]()
        if let codec = entry.codec_name { parts.append(codec.uppercased()) }
        if let w = entry.width, let h = entry.height { parts.append("\(w) × \(h)") }
        if let rate = entry.sample_rate { parts.append("\(rate) Гц") }
        if let count = entry.channels {
          parts.append(count == 1 ? "Моно" : count == 2 ? "Стерео" : "\(count) кан.")
        }
        if let lang = entry.tags?.language, lang != "und" { parts.append(lang.uppercased()) }
        return Stream(id: entry.index, video: picture, title: title.isEmpty ? fallback : title,
          detail: parts.joined(separator: " · "))
      }
    }
  }

  private static func input(_ source: URL) -> [String] {
    // Only self-contained, local media. Do not resolve playlists or external streams.
    ["-v", "error", "-protocol_whitelist", "file", "-format_whitelist",
     "matroska,webm,avi,asf,flv,mov,mp4,m4a,3gp,3g2,mj2,mpeg,mpegts,mxf,ogg,mp3,wav,aac,flac,aiff",
     "-i", source.path]
  }

  static func inspect(_ source: URL, bin: URL? = tools) async throws -> Plan {
    let fm = FileManager.default
    guard source.isFileURL, fm.isReadableFile(atPath: source.path),
      try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw Failure("Файл недоступен для чтения.")
    }
    let stamp = try RecordingTrash.File(source.resolvingSymlinksInPath())
    try Task.checkCancellation()
    let native = try? await check(stamp.id)
    try Task.checkCancellation()
    let ext = source.pathExtension.lowercased()
    if let bin, extensions.contains(ext) || ["mp4", "mov", "m4a", "mp3", "wav", "aac", "flac", "aiff"].contains(ext) {
      var json = Data()
      let inspected = try? await run(bin.appendingPathComponent("ffprobe"), input(stamp.id) + [
        "-show_entries", "stream=index,codec_type,codec_name,width,height,sample_rate,channels:stream_tags=title,language:stream_disposition=attached_pic:format=duration",
        "-of", "json"
      ]) { line in json.append(contentsOf: line.utf8) }
      try Task.checkCancellation()
      if inspected == true, let probe = try? JSONDecoder().decode(Probe.self, from: json) {
        let streams = probe.tracks(labels: native?.media.tracks.map(\.label) ?? [])
        if !streams.isEmpty {
          let direct = native?.media.tracks.count == streams.filter({ !$0.video }).count
            && native?.video == streams.filter(\.video).count
          return Plan(source: stamp, duration: probe.duration ?? native?.media.duration, streams: streams,
            native: direct, bin: bin, selected: Set(streams.map(\.id)))
        }
      }
    }
    // Direct import remains available without the external tools.
    guard let native else {
      if bin == nil { throw Failure("Установите FFmpeg и ffprobe (brew install ffmpeg) и повторите импорт.") }
      throw Failure("Не удалось прочитать дорожки. Проверьте формат и целостность записи.")
    }
    var streams = native.media.tracks.map { Stream(id: $0.id, video: false, title: $0.label, detail: "Аудио") }
    for i in 0..<native.video {
      streams.append(Stream(id: streams.count, video: true, title: "Видео \(i + 1)", detail: "Видео"))
    }
    return Plan(source: stamp, duration: native.media.duration, streams: streams, native: true,
      bin: nil, selected: Set(streams.map(\.id)))
  }

  // A readable container can still have an unsupported audio or video codec.
  private static func check(_ file: URL) async throws -> (media: Media, video: Int) {
    let media = try await Media(file)
    let video = try await media.asset.loadTracks(withMediaType: .video)
    guard try await media.asset.load(.isPlayable) else { throw Failure("Формат не поддерживается.") }
    for track in media.tracks {
      try Task.checkCancellation()
      let reader = try PCMReader(media, track)
      guard try await reader.packet() != nil else { throw Failure("Нет доступных звуковых данных.") }
    }
    for track in video {
      guard try await track.load(.isDecodable) else { throw Failure("Видеокодек не поддерживается.") }
    }
    return (media, video.count)
  }

  static func prepare(_ plan: Plan, in folder: URL,
                      progress: @escaping @Sendable (Progress) async -> Void) async throws -> URL {
    try Task.checkCancellation()
    try plan.source.validate()
    guard !plan.tracks.isEmpty else { throw Failure("Выберите хотя бы одну дорожку.") }
    let source = plan.source.id
    if !plan.needsFolder { return source }
    let fm = FileManager.default
    let ext = plan.format.lowercased()
    try RecordingFolder.prepare(folder)
    try Export.checkSpace(folder, bytes: 0)
    let staging = folder.appendingPathComponent(".vox-import-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: staging) }
    let temp = staging.appendingPathComponent("output.\(ext)")
    if plan.original {
      try fm.copyItem(at: source, to: temp)
    } else {
      try await convert(plan, to: temp, progress: progress)
    }
    try Task.checkCancellation()
    try plan.source.validate()
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
    try Task.checkCancellation()
    var stem = source.deletingPathExtension().lastPathComponent
    while stem.utf8.count > 220 { stem.removeLast() }
    for index in 1...9999 {
      let name = index == 1 ? stem : "\(stem) (\(index))"
      let target = folder.appendingPathComponent(name).appendingPathExtension(ext)
      if fm.fileExists(atPath: target.path) { continue }
      try fm.moveItem(at: temp, to: target)
      return target
    }
    throw Failure("Не удалось подобрать свободное имя для файла.")
  }

  private static func convert(_ plan: Plan, to temp: URL,
                              progress: @escaping @Sendable (Progress) async -> Void) async throws {
    guard let bin = plan.bin else { throw Failure("Чтобы выбрать отдельные дорожки, установите FFmpeg.") }
    let video = plan.video > 0
    var arguments = ["-nostdin", "-n", "-nostats", "-xerror", "-progress", "pipe:1"] + input(plan.source.id)
    // Map absolute input indexes, even if subtitles or cover art precede the selected streams.
    for stream in plan.tracks { arguments += ["-map", "0:\(stream.id)"] }
    if video {
      arguments += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
                    "-threads:v", "6", "-pix_fmt", "yuv420p", "-fps_mode:v", "vfr",
                    "-filter:v", "pad=ceil(iw/2)*2:ceil(ih/2)*2"]
    }
    if plan.audio > 0 { arguments += ["-c:a", "aac", "-b:a", "192k", "-ar", "48000"] }
    arguments += ["-movflags", "+faststart", temp.path]
    await progress(Progress(seconds: 0, duration: plan.duration, video: video))
    let success = try await run(bin.appendingPathComponent("ffmpeg"), arguments) { line in
      let prefix = "out_time_us="
      guard line.hasPrefix(prefix), let us = Int64(line.dropFirst(prefix.count)) else { return }
      await progress(Progress(seconds: max(0, Double(us) / 1_000_000), duration: plan.duration, video: video))
    }
    guard success else {
      try Export.checkSpace(temp.deletingLastPathComponent(), bytes: 0)
      throw Failure("FFmpeg не смог преобразовать файл. Проверьте запись и поддержку кодеков в установленном FFmpeg.")
    }
    if plan.audio == 0 {
      let asset = AVURLAsset(url: temp)
      let tracks = try await asset.loadTracks(withMediaType: .video)
      guard tracks.count == plan.video, try await asset.loadTracks(withMediaType: .audio).isEmpty,
            try await asset.load(.isPlayable) else { throw Failure("Не удалось сохранить видео без звука.") }
    } else {
      let result = try await check(temp)
      guard result.media.tracks.count == plan.audio, result.video == plan.video else {
        throw Failure("После конвертации изменилось число дорожек.")
      }
    }
  }

  static func preview(_ plan: Plan, stream: Int) async throws -> CGImage? {
    if let bin = plan.bin {
      var data = Data()
      let ok = try await run(bin.appendingPathComponent("ffmpeg"), ["-nostdin"] + input(plan.source.id)
        + ["-map", "0:\(stream)", "-frames:v", "1", "-vf", "scale=480:270:force_original_aspect_ratio=decrease",
           "-c:v", "mjpeg", "-f", "image2pipe", "pipe:1"], image: { data = $0 }) { _ in }
      guard ok, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: plan.source.id))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 270)
    return try await generator.image(at: .zero).image
  }

  private static func run(_ executable: URL, _ arguments: [String],
                          image: ((Data) -> Void)? = nil,
                          line: (String) async -> Void) async throws -> Bool {
    try Task.checkCancellation()
    let process = Process()
    let output = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = ["LANG": "C"]
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardOutput = output
    process.qualityOfService = .utility
    try process.run()
    return try await withTaskCancellationHandler {
      do {
        let bytes = output.fileHandleForReading.bytes
        if let image {
          var data = Data()
          for try await byte in bytes { data.append(byte) }
          image(data)
        } else {
          for try await value in bytes.lines {
            try Task.checkCancellation()
            await line(value)
          }
        }
      } catch {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        throw error
      }
      process.waitUntilExit()
      try Task.checkCancellation()
      return process.terminationStatus == 0
    } onCancel: {
      if process.isRunning { process.terminate() }
    }
  }
}
