import AVFoundation
import SwiftUI

@MainActor final class EditSession: ObservableObject, Identifiable {
  let id = UUID()
  let clip: Clip
  @Published var audio: EditAudio?
  @Published var timeline = EditTimeline(frames: 0)
  @Published var active = 0
  @Published var omitted: Set<Int> = []
  @Published var includeMix: Bool?
  @Published var solo: Int?
  @Published var cursor = 0
  @Published var selection: Range<Int>?
  @Published var zoom = 1
  @Published var offset = 0
  @Published var problem: String?
  @Published var splitPlan: SplitPlan?
  @Published var processing: ProcessingTime?
  @Published var saving = false
  @Published var playing = false
  @Published private(set) var history = [EditTimeline]()
  private(set) var levels = [Int: [Float]]()
  private var engine: AVAudioEngine?
  private var ticker: Timer?
  private var token = UUID()
  // Each playback token owns a serial chain of decoding tasks and its own readers.
  private var decoder: Task<Void, Never>?
  private final class PreviewReaders: @unchecked Sendable {
    let byID: [Int: EditAudio.Cursor]
    init(_ tracks: [EditAudio.Channel] = []) {
      byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, EditAudio.Cursor()) })
    }
  }
  private var readers = PreviewReaders()
  private var queued = 0
  private var limit = 0

  init(clip: Clip) { self.clip = clip }

  private var initialPosition = 0.0
  var sourcePosition: Double {
    guard audio != nil else { return initialPosition }
    return Double(timeline.sourceFrame(forEdited: cursor)) / Double(EditAudio.rate)
  }
  func startAt(_ seconds: Double) {
    initialPosition = seconds
    guard audio != nil else { return }
    cursor = timeline.editedFrame(forSource: Int((seconds * Double(EditAudio.rate)).rounded()))
    if cursor < offset || cursor >= offset + visibleCount { magnify(zoom) }
  }

  var visibleCount: Int { max(1, timeline.count / zoom) }
  var maxOffset: Int { max(0, timeline.count - visibleCount) }
  var canSplit: Bool { cursor >= 4800 && timeline.count - cursor >= 4800 }
  var canCut: Bool { selection != nil && timeline.count - (selection?.count ?? 0) >= 4800 }

  func load() async {
    processing = ProcessingTime()
    defer { processing = nil }
    do {
      let result = try await EditAudio.load(clip.id)
      try Task.checkCancellation()
      audio = result
      includeMix = result.meetingMix
      active = result.channels[0].id
      timeline = EditTimeline(frames: result.frames)
      startAt(initialPosition)
      refresh()

    } catch is CancellationError { return } catch { problem = error.localizedDescription }
  }

  func magnify(_ factor: Int) {
    zoom = factor
    offset = max(0, min(maxOffset, cursor - visibleCount / 2))
  }

  func refresh() {
    guard let audio else { return }
    for channel in audio.channels {
      levels[channel.id] = audio.amplitudes(channel, timeline: timeline)
    }
    cursor = min(cursor, timeline.count)
    offset = min(offset, maxOffset)
  }

  func change(_ mutation: (inout EditTimeline) -> Void) {
    stop()
    var next = timeline
    mutation(&next)
    guard next != timeline else { return }
    history.append(timeline)
    timeline = next
    refresh()
  }

  func undo() {
    stop()
    if let old = history.popLast() {
      timeline = old
      selection = nil
      refresh()
    }
  }

  func select(_ first: Int, _ last: Int, channel: Int) {
    stop()
    active = channel
    let range = min(first, last)..<max(first, last)
    selection = range.isEmpty ? nil : range
    cursor = range.lowerBound
  }

  func requestSplit() {
    guard let audio, !saving, canSplit else { return }
    stop()
    splitPlan = SplitPlan(audio: audio, timeline: timeline, cursor: cursor)
  }

  func save(files: Recordings, split: SplitPlan? = nil) async {
    guard let audio, !saving, files.editing === self else { return }
    if let split {
      guard splitPlan?.id == split.id else { return }
      splitPlan = nil
      guard timeline == split.timeline, cursor == split.cursor, canSplit else { return }
    }
    stop()
    processing = ProcessingTime()
    saving = true
    files.exporting = true
    defer {
      processing = nil
      saving = false
      files.exporting = false
    }
    problem = nil
    var latest: URL?
    let edited = timeline
    let parent = ProjectFolder.root(for: clip.id)?.deletingLastPathComponent() ?? clip.id.deletingLastPathComponent()
    do {
      if let split {
        for part in split.parts {
          let stage = try ProjectStage(in: parent)
          let output = try await audio.save(
            edited, range: part.range, plannedURL: stage.media.appendingPathComponent(part.url.lastPathComponent), omitted: omitted,
            includeMix: includeMix)
          let project = try stage.publish(try await stage.describe(output))
          files.register(project, select: false)
          latest = project.audio
        }
      } else {
        let stage = try ProjectStage(in: parent)
        let output = try await audio.save(
          edited, range: 0..<edited.count, plannedURL: stage.media.appendingPathComponent(audio.outputURL("монтаж").lastPathComponent),
          omitted: omitted, includeMix: includeMix)
        let project = try stage.publish(try await stage.describe(output))
        files.register(project, select: false)
        latest = project.audio
      }
      history.removeAll()
      files.editing = nil
      if let latest {
        files.selection = [latest]
        files.query = ""
      }
    } catch {
      problem =
        (latest == nil ? "" : "Первая часть сохранена. Вторая не создана. ")
        + error.localizedDescription
    }
  }

  func stop() {
    token = UUID()
    ticker?.invalidate()
    ticker = nil
    decoder?.cancel()
    decoder = nil
    readers = PreviewReaders()
    engine?.stop()
    engine = nil
    playing = false
  }

  func play() {
    guard let audio else { return }
    if playing {
      stop()
      return
    }
    let begin: Int
    if let selection {
      begin = selection.contains(cursor) ? cursor : selection.lowerBound
    } else {
      begin = cursor >= timeline.count ? 0 : cursor
    }
    limit = selection?.upperBound ?? timeline.count
    cursor = begin
    readers = PreviewReaders(audio.channels)
    queued = begin
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
    self.engine = engine
    do {
      try engine.start()
      playing = true
      for _ in 0..<3 { enqueue(audio, node, format) }
      ticker = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) {
        [weak self, weak node] _ in
        Task { @MainActor in
          guard let self, self.playing, let node, let time = node.lastRenderTime,
            let pos = node.playerTime(forNodeTime: time)
          else { return }
          self.cursor = min(self.limit, begin + max(0, Int(pos.sampleTime)))
          if self.cursor >= self.offset + self.visibleCount || self.cursor < self.offset {
            self.offset = min(self.cursor, self.maxOffset)
          }
        }
      }
    } catch {
      stop()
      problem = error.localizedDescription
    }
  }

  private func enqueue(_ audio: EditAudio, _ node: AVAudioPlayerNode, _ format: AVAudioFormat) {
    guard queued < limit else { return }
    let range = queued..<min(queued + 24000, limit)
    var channels = audio.channels.filter { solo == nil ? !omitted.contains($0.id) : solo == $0.id }
    if solo == nil && channels.count > 1 { channels.removeAll { $0.title == MeetingLabel.backup } }
    queued = range.upperBound
    let current = token
    let tracks = channels
    let previous = decoder
    decoder = Task.detached(priority: .userInitiated) { [weak self, readers, timeline] in
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        var output = [Float](repeating: 0, count: range.count)
        for channel in tracks {
          let pcm = try await audio.samples(channel, timeline: timeline, range: range, cursor: readers.byID[channel.id]!)
          for i in pcm.indices { output[i] += pcm[i] / Float(tracks.count) }
        }
        DispatchQueue.main.async { [weak self, output] in
          guard let self, self.token == current else { return }
          guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(output.count)),
            let samples = buffer.floatChannelData?[0] else { self.stop(); return }
          buffer.frameLength = buffer.frameCapacity
          output.withUnsafeBufferPointer { samples.update(from: $0.baseAddress!, count: output.count) }
          self.schedule(buffer, audio: audio, node: node, format: format, range: range, current: current)
        }
      } catch {
        DispatchQueue.main.async { [weak self] in
          guard let self, self.token == current else { return }
          self.stop()
          self.problem = error.localizedDescription
        }
      }
    }
  }
  private func schedule(_ buffer: AVAudioPCMBuffer, audio: EditAudio, node: AVAudioPlayerNode,
    format: AVAudioFormat, range: Range<Int>, current: UUID) {
    node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) {
      [weak self, weak node] _ in
      Task { @MainActor in
        guard let self, let node, self.token == current, let data = self.audio else { return }
        if range.upperBound >= self.limit {
          self.stop()
          self.cursor = self.limit
        } else {
          self.enqueue(data, node, format)
        }
      }
    }
    if !node.isPlaying { node.play() }
  }
}
