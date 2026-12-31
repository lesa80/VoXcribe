import AVFoundation
import Foundation

enum Merge {
  enum Source: Hashable {
    case audio(Int)
    case video(String)
  }

  struct Lane: Hashable {
    let project: Int
    let source: Source
  }

  struct Candidate {
    let lane: Lane
    let file: URL
    let name: String
    let kind: VideoSource?
    var ranges: [Range<Int64>]
  }

  // Conference clients append counters on reconnect. Do not strip ordinary
  // numbers (e.g. "Камера 2") or reinterpret a remote "Вы (2)" as the local user.
  static func baseName(_ name: String) -> String {
    let clean = name.split { $0.isWhitespace || $0 == "_" }.joined(separator: " ")
    let base = clean.replacingOccurrences(
      of: #"(?:\s*(?:\(\s*[0-9]+\s*\)|\[\s*[0-9]+\s*\]))+$"#, with: "", options: .regularExpression)
    let reserved = [MeetingLabel.localName, MeetingLabel.prefix + MeetingLabel.localName,
      MeetingLabel.telemost + MeetingLabel.localName, MeetingLabel.backup, MeetingLabel.mix, MeetingLabel.telemostMix, "Микс"]
    if base.isEmpty || reserved.contains(where: { $0.caseInsensitiveCompare(base) == .orderedSame }) {
      return clean
    }
    return base
  }

  struct Match: Identifiable {
    struct ID: Hashable {
      let name: String
      let kind: VideoSource?
      struct Member: Hashable {
        let file: URL
        let source: Source
      }
      let members: Set<Member>
    }
    let tracks: [Candidate]
    var id: ID {
      ID(name: Merge.baseName(tracks[0].name).lowercased(), kind: tracks[0].kind, members: Set(
        tracks.map { ID.Member(file: $0.file, source: $0.lane.source) }))
    }
    var outputName: String {
      tracks.first { $0.name == Merge.baseName($0.name) }?.name ?? Merge.baseName(tracks[0].name)
    }
    var title: String { MeetingLabel.display(outputName) }
    var isVideo: Bool { tracks[0].kind != nil }
  }

  // All ranges are half-open, on the same 48 kHz clock as the M4A writer.
  // A gap between two fragments remains available to another track.
  static func matches(_ candidates: [Candidate]) -> [Match] {
    var groups = [[Candidate]]()
    var indices = [String: [Int]]()
    for item in candidates where !item.ranges.isEmpty {
      let name = baseName(item.name).lowercased()
      guard !name.isEmpty else { continue }
      if let index = indices[name]?.first(where: { index in
        let group = groups[index]
        guard group[0].kind == item.kind else { return false }
        return !group.contains { other in
          other.ranges.contains { span in item.ranges.contains { $0.overlaps(span) } }
        }
      }) {
        groups[index].append(item)
      } else {
        indices[name, default: []].append(groups.count)
        groups.append([item])
      }
    }
    return groups.filter { $0.count > 1 }.map(Match.init)
  }

  // A participant who rejoins a meeting may have two full-length AAC tracks
  // padded with silence. Only trim exact zeroes, never quiet speech.
  private static func signalRange(_ media: Media, _ track: Track) async throws -> Range<Int64>? {
    let reader = try PCMReader(media, track, sampleRate: 48000)
    var start: Int64?
    var end: Int64 = 0
    while let samples = try await reader.packet() {
      try Task.checkCancellation()
      guard let last = samples.lastIndex(where: { $0 != 0 }) else { continue }
      let position = Int64((reader.packetTime * 48000).rounded())
      if start == nil, let first = samples.firstIndex(where: { $0 != 0 }) {
        start = position + Int64(first)
      }
      end = position + Int64(last + 1)
    }
    guard let start, end > start else { return nil }
    return start..<end
  }

  static func inspect(_ files: [URL]) async throws -> [Match] {
    var candidates = [Candidate]()
    var offset: Int64 = 0
    for (project, url) in files.enumerated() {
      try Task.checkCancellation()
      let media = try await Media(url)
      let frames = Int64((media.duration * 48000).rounded())
      func span(_ start: Double, _ end: Double) -> Range<Int64>? {
        guard start.isFinite, end.isFinite, start < media.duration, end > max(0, start) else { return nil }
        let a = Int64((max(0, start) * 48000).rounded())
        let b = Int64((min(media.duration, end) * 48000).rounded())
        return a < b ? (offset + a)..<(offset + b) : nil
      }
      let duplicates = Dictionary(grouping: media.sourceTracks) { baseName($0.label).lowercased() }
      for track in media.sourceTracks {
        let time = try await track.audio.load(.timeRange)
        guard var range = span(time.start.seconds, time.end.seconds) else { continue }
        if (duplicates[baseName(track.label).lowercased()]?.count ?? 0) > 1,
          let signal = try await signalRange(media, track) {
          range = range.clamped(to: (offset + signal.lowerBound)..<(offset + signal.upperBound))
          guard !range.isEmpty else { continue }
        }
        candidates.append(Candidate(lane: Lane(project: project, source: .audio(track.id)),
          file: url, name: track.label.trimmingCharacters(in: .whitespacesAndNewlines), kind: nil, ranges: [range]))
      }
      if url.pathExtension.lowercased() == "m4a",
        FileManager.default.fileExists(atPath: Export.videoJournal(for: url).path) {
        let journal = try VideoJournal.read(url).journal
        var lanes = [String: Int]()
        for (index, clip) in (journal.videoClips ?? []).enumerated() {
          try Task.checkCancellation()
          let key = clip.laneKey(index: index)
          let name: String
          if let local = clip.mergedTitle ?? clip.localName { name = local }
          else if let participant = clip.laneParticipant(index: index) {
            // Participant IDs are local to one room. Only a real label can match.
            guard let label = journal.participantTracks?[participant] else { continue }
            let title = clip.source == .cameras ? "Камера" : clip.source.title
            name = title + " · " + MeetingLabel.display(label)
          } else { name = clip.source.title }
          let file = try clip.file(for: url)
          let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
          guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("Недоступен видеофрагмент «\(file.lastPathComponent)».")
          }
          let length = try await track.load(.timeRange).duration.seconds
          let end = clip.audioSeconds + min(clip.duration ?? length, length - (clip.sourceOffset ?? 0))
          guard let range = span(clip.audioSeconds, end) else { continue }
          if let existing = lanes[key] {
            candidates[existing].ranges.append(range)
          } else {
            lanes[key] = candidates.count
            candidates.append(Candidate(lane: Lane(project: project, source: .video(key)),
              file: url, name: name, kind: clip.source, ranges: [range]))
          }
        }
      } else {
        for (id, track) in try await media.asset.loadTracks(withMediaType: .video).enumerated() {
          let bounds = try await track.load(.timeRange)
          guard let range = span(bounds.start.seconds, bounds.end.seconds) else { continue }
          candidates.append(Candidate(lane: Lane(project: project, source: .video("import-\(id)")),
            file: url, name: "\(url.lastPathComponent) · Видео \(id + 1)", kind: .screen, ranges: [range]))
        }
      }
      offset += frames
    }
    return matches(candidates)
  }

  static func save(_ files: [URL], in directory: URL, joining: Set<Match.ID> = []) async throws -> URL {
    try await saveProject(files, in: directory, joining: joining).audio
  }

  static func saveProject(_ files: [URL], in directory: URL, expectedVideos: Set<String> = [],
    joining: Set<Match.ID> = []) async throws
    -> (audio: URL, videos: [URL])
  {
    guard files.count >= 2 else { throw Failure("Выберите минимум две записи.") }
    var targets = [Lane: Lane]()
    var intervals = [Lane: Range<Int64>]()
    var titles = [Lane: String]()
    if !joining.isEmpty {
      // Recheck the actual files after the dialog, including overlap and input order.
      let approved = try await inspect(files).filter { joining.contains($0.id) }
      guard approved.count == joining.count else {
        throw Failure("Состав дорожек изменился. Проверьте объединение ещё раз.")
      }
      for match in approved {
        let title = match.outputName
        for item in match.tracks {
          titles[item.lane] = title
          targets[item.lane] = match.tracks[0].lane
          intervals[item.lane] = item.ranges[0]
        }
      }
    }
    try RecordingFolder.prepare(directory)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    var indices = [Lane: Int]()
    var names = [Int: String]()
    var outputs = [PCMTrack]()
    var meeting = false
    var video = Videos()
    var offset: Int64 = 0
    for (index, file) in files.enumerated() {
      try Task.checkCancellation()
      let stamp = try RecordingTrash.File(file)
      let media = try await Media(file)
      meeting = meeting || media.isMeeting
      let frames = Int64((media.duration * 48000).rounded())
      guard frames > 0 else { throw Failure("Запись слишком короткая.") }
      func lane(_ track: Track) -> Lane { Lane(project: index, source: .audio(track.id)) }
      var voices = [Int: (name: String, occurrence: Int)]()
      for source in media.sourceTracks {
        let origin = lane(source)
        let target = targets[origin] ?? origin
        let label = titles[origin] ?? source.label
        let name = MeetingLabel.isMix(label) ? label + " (источник)" : label
        let id = indices[target] ?? outputs.count
        if indices[target] == nil {
          indices[target] = id
          names[id] = name
          outputs.append(try PCMTrack(temp.appendingPathComponent("\(id).pcm")))
        }
        voices[source.id] = (name, names.filter { $0.key < id && $0.value == name }.count)
      }
      try await video.append(media, index: index, start: Double(offset) / 48000,
        duration: Double(frames) / 48000, in: temp, targets: targets, titles: titles, outputVoices: voices)

      // A container can list a later track before an earlier one. PCMTrack writes forward only.
      let ordered = media.sourceTracks.sorted {
        (intervals[lane($0)]?.lowerBound ?? offset) < (intervals[lane($1)]?.lowerBound ?? offset)
      }
      for source in ordered {
        let origin = lane(source)
        let id = indices[targets[origin] ?? origin]!
        let range = intervals[origin] ?? offset..<(offset + frames)
        let reader = try PCMReader(media, source, sampleRate: 48000)
        var wrote = false
        while let samples = try await reader.packet() {
          try Task.checkCancellation()
          // Keep late starts and gaps. Clip codec priming and padding at each join.
          let pos = Int64((reader.packetTime * 48000).rounded())
          let first = max(0, range.lowerBound - offset - pos)
          let end = min(Int64(samples.count), range.upperBound - offset - pos)
          guard end > first else { continue }
          let data = samples[Int(first)..<Int(end)].withUnsafeBytes { Data($0) }
          try outputs[id].append(data, at: Double(offset + pos + first) / 48000)
          wrote = true
        }
        guard wrote else { throw Failure("Нет звука на дорожке «\(source.label)».") }
      }
      try stamp.validate()
      offset += frames
    }
    let copied = Set(video.sources.values.map { $0.id.path })
    guard expectedVideos.isSubset(of: copied) else {
      throw Failure("Не все видеофрагменты найдены в журналах исходных проектов. Проверьте файлы рядом с аудио.")
    }
    for output in outputs { try output.finish(limit: offset) }
    try String(offset).write(
      to: temp.appendingPathComponent("frames"), atomically: true, encoding: .utf8)
    if meeting { try MeetingManifest(names: names, mix: true).persist(temp) }
    if !video.clips.isEmpty {
      let journal = VideoJournal(videoClips: video.clips, participantTracks: video.participants)
      try JSONEncoder().encode(journal).write(
        to: temp.appendingPathComponent(meeting ? Export.journalFile : Export.screenFile))
    }
    let audio = try await Export(
      folder: temp,
      destination: .automatic(Date(), directory: directory, prefix: "Объединённая запись"),
      videoSources: video.sources
    ).save(trackLabels: names)
    return (audio, video.clips.map { Export.videoURL(for: audio, suffix: $0.suffix) })
  }

  private struct Videos {
    var clips = [VideoClip]()
    var sources = [String: RecordingTrash.File]()
    var participants = [String: String]()

    var laneIDs = [Lane: Int]()

    mutating func append(_ media: Media, index: Int, start: Double, duration: Double, in folder: URL,
      targets: [Lane: Lane], titles: [Lane: String], outputVoices: [Int: (name: String, occurrence: Int)]) async throws {
      func laneID(_ key: String) -> Int {
        let original = Lane(project: index, source: .video(key))
        let target = targets[original] ?? original
        if let id = laneIDs[target] { return id }
        let id = laneIDs.count
        laneIDs[target] = id
        return id
      }
      let audio = media.url
      let path = Export.videoJournal(for: audio)
      if audio.pathExtension.lowercased() == "m4a", FileManager.default.fileExists(atPath: path.path) {
        let stamp = try RecordingTrash.File(path)
        let journal = try VideoJournal.read(audio).journal
        for (clipIndex, entry) in (journal.videoClips ?? []).enumerated() {
          try Task.checkCancellation()
          let file = try entry.file(for: audio)
          let suffix = try nextSuffix(local: entry.localName != nil)
          let video: VideoClip.Segment
          do {
            video = try await entry.open(file, duration: duration)
            sources[suffix] = video.stamp
          } catch {
            throw Failure("Не удалось перенести видео «\(file.lastPathComponent)». " + error.localizedDescription)
          }
          // Participant IDs and display IDs are local to their recording.
          let participant = entry.participant.map { "\(index):\($0)" }
          var occurrence: Int?
          if let participant, let original = entry.participant, let label = journal.participantTracks?[original] {
            participants[participant] = label
            let voices = media.sourceTracks.filter { $0.label == label }
            let n = entry.voiceOccurrence ?? 0
            if voices.indices.contains(n), voices.count == 1 || entry.voiceOccurrence != nil {
              if let mapped = outputVoices[voices[n].id] {
                participants[participant] = mapped.name
                occurrence = mapped.occurrence
              }
            }
          }
          let key = entry.laneKey(index: clipIndex)
          let title = titles[Lane(project: index, source: .video(key))] ?? entry.mergedTitle
          clips.append(VideoClip(mergedLane: laneID(key), mergedTitle: title, voiceOccurrence: occurrence,
            suffix: suffix, source: entry.source, participant: participant,
            audioSeconds: start + video.range.lowerBound, width: entry.width, height: entry.height,
            localName: entry.localName, sourceOffset: video.offset,
            duration: video.range.upperBound - video.range.lowerBound))
        }
        try stamp.validate()
        return
      }

      // An imported movie has no VoXcribe sidecar. Extract each video track
      // without its audio, which is already on the merged M4A timeline.
      for (id, track) in try await media.asset.loadTracks(withMediaType: .video).enumerated() {
        try Task.checkCancellation()
        let suffix = try nextSuffix(local: true)
        let target = folder.appendingPathComponent(suffix)
        let (bounds, size, transform) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
        let composition = AVMutableComposition()
        guard let stream = composition.addMutableTrack(withMediaType: .video,
          preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure("Не удалось добавить видео.") }
        try stream.insertTimeRange(bounds, of: track, at: .zero)
        stream.preferredTransform = transform
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
          export.supportedFileTypes.contains(.mp4) else {
          throw Failure("Не удалось перенести видео из «\(audio.lastPathComponent)» в MP4.")
        }
        if #available(macOS 15, *) {
          try await export.export(to: target, as: .mp4)
        } else {
          export.outputURL = target
          export.outputFileType = .mp4
          await export.export()
          guard export.status == .completed else { throw export.error ?? Failure("Ошибка копирования видео.") }
        }
        let key = "import-\(id)"
        let clip = VideoClip(mergedLane: laneID(key), mergedTitle: titles[Lane(project: index, source: .video(key))],
          suffix: suffix, source: .screen, participant: "\(index):video-\(id)",
          audioSeconds: start + max(0, bounds.start.seconds), width: Int(size.width), height: Int(size.height),
          localName: "\(audio.lastPathComponent) · Видео \(id + 1)", sourceOffset: max(0, -bounds.start.seconds),
          duration: min(duration, bounds.end.seconds) - max(0, bounds.start.seconds))
        _ = try await clip.open(target, duration: start + duration)
        clips.append(clip)
      }
    }

    private func nextSuffix(local: Bool) throws -> String {
      guard clips.count < VideoJournal.limit else {
        throw Failure("В одном проекте может быть до \(VideoJournal.limit) видеофрагментов.")
      }
      return "\(clips.count + 1)." + (local ? "screen.mp4" : "jitsi.mp4")
    }
  }
}
