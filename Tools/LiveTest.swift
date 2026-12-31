import AVFoundation

@main struct LiveTest {
  @MainActor static func main() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2])
    let binary = URL(fileURLWithPath: CommandLine.arguments[1])
    let file = try AVAudioFile(forReading: folder.appendingPathComponent("speech.wav"))
    let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
    try file.read(into: audio)
    let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
    let packed = samples.map { Int16(clamping: Int($0 * 32768)) }
    try packed.withUnsafeBytes { try Data($0).write(to: folder.appendingPathComponent("2.pcm")) }
    for id in [0, 1] {
      try samples.withUnsafeBytes { try Data($0).write(to: folder.appendingPathComponent("\(id).pcm")) }
    }
    let duration = Double(samples.count) / 48000
    for meeting in [true, false] {
      let names = meeting ? [0: MeetingLabel.mix, 1: MeetingLabel.backup, 2: "Jitsi · Вы"] : [0: "Микрофон"]
      let live = LiveSpeech(folder: folder, model: .giga, language: "ru", start: 0, binary: binary)
      var partial: LiveLine?
      var result = [LiveLine]()
      for time in [1.5, 2.1, duration, duration + 1] {
        let snapshot = await withCheckedContinuation { continuation in
          live.read(labels: names, meeting: meeting, until: time, flush: !meeting && time >= duration,
                    partials: meeting) { continuation.resume(returning: $0) }
        }
        if let error = snapshot.issue { throw Failure(error) }
        if let line = snapshot.drafts.first {
          precondition(meeting && line.draft && (partial == nil || partial?.id == line.id))
          partial = line
        }
        result += snapshot.added
      }
      precondition(!result.isEmpty && (meeting ? partial?.id == result.first?.id : partial == nil))
      precondition(result.allSatisfy { !$0.draft && $0.mine == meeting && $0.track == (meeting ? 2 : 0) })
      let text = result.map(\.text).joined(separator: " ")
      print(text)
      precondition(text.lowercased().contains("пятниц"))
    }
    if SpeechModel.tiny.installed {
      let tiny = LiveSpeech(folder: folder, model: .tiny, language: "ru", start: 0, binary: binary, economy: true)
      var final = [LiveLine]()
      var sawDraft = false
      for t in [1.5, 2.5, duration, duration + 1] {
        let snapshot = await withCheckedContinuation { continuation in
          tiny.read(labels: [0: "Микрофон", 1: "Система"], meeting: false,
                    until: t, flush: t > duration, partials: true) { continuation.resume(returning: $0) }
        }
        if let issue = snapshot.issue { throw Failure(issue) }
        sawDraft = sawDraft || !snapshot.drafts.isEmpty
        final += snapshot.added
      }
      precondition(sawDraft && Set(final.map(\.track)) == [0, 1])
      precondition(final.allSatisfy { !$0.draft && $0.words?.isEmpty == false })
      for track in [0, 1] {
        let text = final.filter { $0.track == track }.map(\.text).joined(separator: " ")
        precondition(text.lowercased().contains("пятниц"))
      }
      print("PASS TinyASR parallel tracks, drafts, commits and timestamps")
    }
    // A new track may start long after the meeting. It must not replay the silent hour.
    let late = folder.appendingPathComponent("3.pcm")
    let start = 3600.0
    try Data().write(to: late)
    let handle = try FileHandle(forWritingTo: late)
    try handle.seek(toOffset: UInt64(start * 48000 * 2))
    try packed.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
    try handle.close()
    let joined = LiveSpeech(folder: folder, model: .giga, language: "ru", start: 0, binary: binary)
    let reply = await withCheckedContinuation { continuation in
      joined.read(labels: [3: "Jitsi · Анна"], meeting: true, until: start + 2, flush: false,
                  partials: true) { continuation.resume(returning: $0) }
    }
    precondition(reply.drafts.first?.track == 3 && reply.drafts.first!.start > start - 1)
    print("PASS sparse late participant")
    let saved = try Data(contentsOf: folder.appendingPathComponent(LiveSpeech.journal))
    let lines = try saved.split(separator: 10).map { try JSONDecoder().decode(LiveLine.self, from: Data($0)) }
    precondition(Set(lines.map(\.track)) == (SpeechModel.tiny.installed ? [0, 1, 2] : [0, 2]) && lines.allSatisfy { !$0.draft })
    print("PASS live GigaAM, partial replacement, silence, flush, separate tracks and journal")
  }
}
