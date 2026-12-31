import AVFoundation
import Foundation

enum MovieLayout: String, CaseIterable, Codable {
  case auto = "Авто", inset = "Картинка в картинке", grid = "Сетка"
  var limit: Int { self == .auto ? 1 : (self == .inset ? 2 : 4) }
}

struct MovieSelection: Equatable, Codable {
  enum Sound: String, Codable { case all, individual, backup }
  var order: [Int]
  var enabled: Set<Int>
  var excluded = Set<Int>()
  var layout = MovieLayout.auto
  var sound = Sound.all
  var voices: Set<Int>
  var height = 1080
  var fps = 30
}

// Only portable export choices belong in defaults. In particular, MovieSelection
// contains recording-specific participant, source and fragment IDs.
struct MoviePreferences: Codable, Equatable {
  static let key = "movieExportPreferences.v1"
  var style = MovieStyle()
  var layout = MovieLayout.auto
  var height = 1080
  var fps = 30

  static func load(from defaults: UserDefaults) -> Self {
    guard let data = defaults.data(forKey: key),
      let value = try? PropertyListDecoder().decode(Self.self, from: data),
      value.valid else { return Self() }
    return value
  }

  var valid: Bool {
    let value = self
    guard [720, 1080].contains(value.height), [5, 15, 30].contains(value.fps),
      MovieStyle.scaleRange.contains(value.style.scale),
      MovieStyle.chatWidthRange.contains(value.style.chatWidth),
      (0...1).contains(value.style.chatOverlap),
      (0...1).contains(value.style.title.position.x), (0...1).contains(value.style.title.position.y),
      (0...1).contains(value.style.title.transparency), value.style.title.format.valid,
      (0...30).contains(value.style.holdSeconds),
      (0...1).contains(value.style.transparency),
      (0...1).contains(value.style.position.x), (0...1).contains(value.style.position.y),
      [64, 96, 128].contains(value.style.encoding.audioKbps),
      MovieEncoding.manualRange.contains(value.style.encoding.manualKbps),
      !(value.style.overlay == .chat && value.style.subtitles == .burned)
    else { return false }
    return true
  }

  func save(to defaults: UserDefaults) {
    if let data = try? PropertyListEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
  }

  func apply(to selection: inout MovieSelection) {
    selection.layout = layout
    selection.height = height
    selection.fps = fps
  }

  // Unavailable text is a property of this recording or voice selection.
  // Never save that temporary fallback over the user's chat and subtitle choices.
  func availableStyle(hasText: Bool) -> MovieStyle {
    var result = style
    if !hasText {
      if result.overlay == .chat { result.overlay = .off }
      result.subtitles = .off
    }
    return result
  }

  mutating func updateStyle(_ newValue: MovieStyle, hasText: Bool) {
    var result = newValue
    if !hasText {
      if result.overlay == .off && style.overlay == .chat { result.overlay = .chat }
      result.subtitles = style.subtitles
    }
    if result.overlay == .chat && result.subtitles == .burned { result.subtitles = .off }
    style = result
  }
}

struct MovieTimeline {
  struct Interval: Equatable {
    let id: Int
    let lane: Int
    let range: Range<Double>
  }
  struct Shot {
    var range: Range<Double>
    let images: [Int]
  }
  let shots: [Shot]
  let gaps: [Range<Double>]
  var missing: Double { gaps.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

  // Sweep once over clip boundaries, irrespective of duration or output frame rate.
  init(_ intervals: [Interval], duration: Double, selection: MovieSelection) {
    let order = selection.order.filter { selection.enabled.contains($0) }.prefix(4)
    let active = intervals.filter { order.contains($0.lane) && !selection.excluded.contains($0.id) }
    let starts = Dictionary(grouping: active) { $0.range.lowerBound }
    let ends = Dictionary(grouping: active) { $0.range.upperBound }
    let times = Set(starts.keys).union(ends.keys).union([0, duration]).sorted()
    var lanes = [Int: [Interval]]()
    var result = [Shot]()
    for (time, next) in zip(times, times.dropFirst()) {
      for clip in ends[time] ?? [] { lanes[clip.lane]?.removeAll { $0.id == clip.id } }
      for clip in (starts[time] ?? []).sorted(by: { $0.id < $1.id }) {
        lanes[clip.lane, default: []].append(clip)
      }
      let shown = Array(order.compactMap { lanes[$0]?.last?.id }.prefix(selection.layout.limit))
      if let last = result.last, last.images == shown {
        result[result.count - 1].range = last.range.lowerBound..<next
      } else {
        result.append(Shot(range: time..<next, images: shown))
      }
    }
    shots = result
    gaps = result.filter { $0.images.isEmpty }.map(\.range)
  }

  static func coverage(_ intervals: [Interval]) -> Double {
    var end = 0.0, total = 0.0
    for item in intervals.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
      total += max(0, item.range.upperBound - max(end, item.range.lowerBound))
      end = max(end, item.range.upperBound)
    }
    return total
  }
}

struct MovieProject {
  struct Part: Identifiable {
    let id: Int
    let url: URL
    let interval: MovieTimeline.Interval?
    let asset: AVURLAsset?
    let track: AVAssetTrack?
    let size: CGSize
    let transform: CGAffineTransform
    let stamp: RecordingTrash.File?
    let issue: String?
    let sourceStart: Double
  }
  struct Lane: Identifiable {
    let id: Int
    let kind: VideoSource
    let name: String
    var participantTrack: Int?
    var parts: [Part] = []
    var intervals: [MovieTimeline.Interval] { parts.compactMap(\.interval) }
  }
  let media: Media
  let audioFile: RecordingTrash.File
  let journalFile: RecordingTrash.File
  var heading: MovieHeading
  let lanes: [Lane]
  let parts: [Part]
  let card: MovieCard
  var voices: [Track] {
    media.tracks.filter { !MeetingLabel.isMix($0.label) && $0.label != MeetingLabel.backup }
  }
  var backup: Track? { media.tracks.first { $0.label == MeetingLabel.backup } }
  func soundTracks(_ choice: MovieSelection) -> [Track] {
    switch choice.sound {
    case .backup: return media.tracks.filter { $0.label == MeetingLabel.backup }
    case .individual: return voices.filter { choice.voices.contains($0.id) }
    case .all:
      if let mix = media.tracks.first(where: { MeetingLabel.isMix($0.label) }) { return [mix] }
      return voices
    }
  }
  var initial: MovieSelection {
    var choice = MovieSelection(order: lanes.map(\.id),
      enabled: Set(lanes.filter { ($0.kind == .screen || $0.kind == .speaker) && !$0.intervals.isEmpty }
        .prefix(4).map(\.id)), voices: Set(voices.map(\.id)))
    choice.excluded = Set(parts.filter { $0.issue != nil }.map(\.id))
    return choice
  }
  func timeline(_ choice: MovieSelection) -> MovieTimeline {
    MovieTimeline(parts.compactMap(\.interval), duration: media.duration, selection: choice)
  }

  static func videoClips(_ url: URL) -> [VideoClip] {
    guard url.pathExtension.lowercased() == "m4a" else { return [] }
    return (try? VideoJournal.read(url).journal.videoClips) ?? []
  }

  static func videoCount(_ url: URL) async -> Int {
    if url.pathExtension.lowercased() == "m4a" {
      let clips = videoClips(url)
      return Set(clips.enumerated().map { $0.element.laneKey(index: $0.offset) }).count
    }
    return (try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).count) ?? 0
  }

  // Imported movies carry their own timeline. Keep their tracks in place, including
  // leading gaps, and invalidate saved edits when that single input changes.
  private static func embeddedMovie(_ url: URL) async throws -> MovieProject {
    let file = try RecordingTrash.File(url)
    let media = try await Media(url)
    let tracks = try await media.asset.loadTracks(withMediaType: .video)
    guard !tracks.isEmpty else { throw Failure("В этом проекте нет видео.") }
    var parts = [Part](), lanes = [Lane]()
    for (id, track) in tracks.enumerated() {
      try Task.checkCancellation()
      let (range, size, transform) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
      let start = max(0, range.start.seconds), end = min(media.duration, range.end.seconds)
      guard start < end, size.width > 0, size.height > 0 else { throw Failure("Некорректная видеодорожка.") }
      let interval = MovieTimeline.Interval(id: id, lane: id, range: start..<end)
      let part = Part(id: id, url: url, interval: interval, asset: media.asset, track: track,
        size: size, transform: transform, stamp: file, issue: nil, sourceStart: start)
      let name = tracks.count == 1 ? url.lastPathComponent : "Видео \(id + 1)"
      lanes.append(Lane(id: id, kind: .screen, name: name, participantTrack: nil, parts: [part]))
      parts.append(part)
    }
    try file.validate()
    return MovieProject(media: media, audioFile: file, journalFile: file,
      heading: try recordingHeading(url, journal: Data()), lanes: lanes, parts: parts, card: try await MovieCard.make())
  }

  // Title metadata is optional. Older journals still contain usable video timings.
  static func recordingHeading(_ audio: URL, journal: Data) throws -> MovieHeading {
    struct Metadata: Decodable {
      struct Event: Decodable {
        struct State: Decodable {
          struct Room: Decodable { let name, subject, displayName: String? }
          let room: Room?
        }
        let state: State?
      }
      let startedAt: String?
      let events: [Event]?
    }
    let metadata = try? JSONDecoder().decode(Metadata.self, from: journal)
    let rooms = (metadata?.events ?? []).reversed().compactMap { $0.state?.room }
    var title: String?
    for key in [\Metadata.Event.State.Room.subject, \.displayName, \.name] {
      if let value = rooms.lazy.compactMap({ $0[keyPath: key] }).first(where: {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("://")
      }) {
        title = value
        break
      }
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
    var filename = audio.deletingPathExtension().lastPathComponent
    let stamp = String(filename.prefix(19))
    var fileStart: Date?
    if filename.dropFirst(19).first == " ", let date = formatter.date(from: stamp),
      formatter.string(from: date) == stamp {
      fileStart = date
      filename = String(filename.dropFirst(20))
    }
    let started = metadata?.startedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
    let created = try? audio.resourceValues(forKeys: [.creationDateKey]).creationDate
    formatter.dateFormat = "dd.MM.yyyy  ·  HH:mm"
    let timestamp = started ?? fileStart ?? created
    let date = timestamp.map { formatter.string(from: $0) } ?? "Дата неизвестна"
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.dateFormat = "d MMMM yyyy"
    let day = timestamp.map { formatter.string(from: $0) }
    let name = (title ?? filename).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return MovieHeading(name: name.isEmpty ? "Запись" : String(name.prefix(512)), date: date, day: day)
  }

  static func load(_ url: URL) async throws -> MovieProject {
    if url.pathExtension.lowercased() != "m4a" { return try await embeddedMovie(url) }
    guard let journalFile = try? RecordingTrash.File(Export.videoJournal(for: url)) else {
      throw Failure("Для синхронизации видео нужен исходный журнал видео.")
    }
    let (journal, data) = try VideoJournal.read(url)
    try journalFile.validate()
    guard let clips = journal.videoClips, !clips.isEmpty, clips.count <= VideoJournal.limit else {
      throw Failure("В журнале нет подходящих отметок времени для видео.")
    }
    let audioFile = try RecordingTrash.File(url)
    let media = try await Media(url)
    var lanes = [Lane](), parts = [Part]()
    var ids = [String: Int]()
    for (i, entry) in clips.enumerated() {
      try Task.checkCancellation()
      let kind = entry.source
      let participant = entry.laneParticipant(index: i)
      let key = entry.laneKey(index: i)
      let lane = ids[key] ?? lanes.count
      let label = participant.flatMap { journal.participantTracks?[$0] }
      let tracks = media.tracks.filter { $0.label == label }
      let occurrence = entry.voiceOccurrence ?? 0
      let voice = (tracks.count == 1 || entry.voiceOccurrence != nil) && tracks.indices.contains(occurrence)
        ? tracks[occurrence].id : nil
      if ids[key] == nil {
        ids[key] = lane
        var name = kind == .cameras ? "Камера" : kind.title
        if let local = entry.mergedTitle ?? entry.localName { name = local }
        else if participant != nil {
          if let label {
            name += " · " + MeetingLabel.display(label)
          } else {
            name += " · \(lane + 1)"
          }
        }
        if lanes.contains(where: { $0.name == name }) { name += " (\(lane + 1))" }
        lanes.append(Lane(id: lane, kind: kind, name: name, participantTrack: voice))
      } else if lanes[lane].participantTrack != voice {
        // The user can join cameras while keeping the voices separate.
        lanes[lane].participantTrack = nil
      }
      let file = try entry.file(for: url)
      let part: Part
      do {
        let video = try await entry.open(file, duration: media.duration)
        let interval = MovieTimeline.Interval(id: i, lane: lane, range: video.range)
        part = Part(id: i, url: file, interval: interval, asset: video.asset, track: video.track,
          size: video.size, transform: video.transform, stamp: video.stamp, issue: nil, sourceStart: video.sourceStart)
      } catch {
        part = Part(id: i, url: file, interval: nil, asset: nil, track: nil, size: .zero, transform: .identity,
          stamp: nil, issue: error.localizedDescription, sourceStart: 0)
      }
      lanes[lane].parts.append(part)
      parts.append(part)
    }
    let priority: [VideoSource] = [.screen, .speaker, .tab, .cameras, .mine]
    lanes.sort { priority.firstIndex(of: $0.kind)! < priority.firstIndex(of: $1.kind)! }
    try Task.checkCancellation()
    try audioFile.validate()
    let card = try await MovieCard.make()
    return MovieProject(media: media, audioFile: audioFile, journalFile: journalFile,
      heading: try recordingHeading(url, journal: data), lanes: lanes, parts: parts, card: card)
  }
}
