import AVFoundation
import Foundation

@main struct AutoTest {
  @MainActor static func main() async {
    do { try await run() } catch {
      print("AUTO TEST FAILED", error)
      exit(1)
    }
  }
  @MainActor static func run() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let scratch = root.appendingPathComponent("cache")
    let fm = FileManager.default
    let suite = "app.voxcribe.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let filter = AppFilter(defaults: defaults)
    guard filter.ids == nil else { throw Failure("Unexpected filter") }
    filter.restricted = true
    do {
      _ = try SystemTap.description(uid: "test", apps: filter.ids)
      throw CocoaError(.fileWriteUnknown)
    } catch is Failure {}
    filter.add("com.example.audio", name: "Audio")
    if #available(macOS 26, *) {
      let tap = try SystemTap.description(uid: "test", apps: AppFilter(defaults: defaults).ids)
      guard !tap.isExclusive, tap.bundleIDs == ["com.example.audio"], tap.isProcessRestoreEnabled
      else { throw Failure("Unsafe application filter") }
    }
    print("Фильтр приложений и запрет пустого списка проверены")
    let verifier = SpeechVerifier(folder: URL(fileURLWithPath: CommandLine.arguments[2]))
    let auto = AutoSegments(root: scratch, directory: root, verifier: verifier, timeout: 30)
    let source = try await Media(root.appendingPathComponent("speech.aiff"))
    let speechReader = try PCMReader(source, source.tracks[0], sampleRate: 48000)
    var speech = [Float]()
    while let block = try await speechReader.packet() { speech += block }
    guard speech.count >= 120000, SpeechVerifier.meaningful("Да!"),
      !SpeechVerifier.meaningful("Эээ, ммм...")
    else { throw Failure("Bad fixture") }
    let hum = (0..<480).map { Float(0.006) * sin(Float($0) * Float.pi / 240) }
    let tone = (0..<480).map { Float(0.25) * sin(Float($0) * Float.pi / 48) }
    func detectFixture(_ pcm: [Float]) async throws -> Double? {
      let length = Double(pcm.count) / 48000
      let packet = SpeechPacket(id: 0, time: 0, data: pcm.withUnsafeBytes { Data($0) })
      return try await verifier.check(
        SpeechProbe(token: 1, start: 0, end: length, activity: [0: length], blocks: [packet]))
    }
    // Changing broadband noise passes the amplitude/modulation gate but should not reach ASR.
    var seed = UInt32(912387)
    let hiss = (0..<120000).map { i -> Float in
      seed = seed &* 1_664_525 &+ 1_013_904_223
      return (Float(seed) / Float(UInt32.max) - 0.5) * (i / 2400 % 3 == 0 ? 0.055 : 0.012)
    }
    let quiet = speech.prefix(120000).map { $0 * 0.035 }
    guard try await detectFixture(hiss) == nil, try await detectFixture(quiet) != nil else {
      throw Failure("VAD failed noise or quiet speech")
    }
    let detector = try Silero(
      url: URL(fileURLWithPath: CommandLine.arguments[2]).deletingLastPathComponent()
        .appendingPathComponent("VAD/Silero.mlmodelc"))
    guard try detector.lastVoice(in: Array(hiss.prefix(40000))) == nil,
      try detector.lastVoice(in: Array(repeating: Float(0), count: 48000)) == nil
    else {
      throw Failure("Silero false positive")
    }
    print("Silero VAD: переменный шум, тишина и тихая речь проверены")
    func feed(_ id: Int, _ tick: Int, _ values: [Float]) throws {
      let rms = sqrt(values.reduce(Float(0)) { $0 + $1 * $1 } / Float(values.count))
      try auto.receive(
        id: id, data: values.withUnsafeBytes { Data($0) }, time: Double(tick) / 100, rms: rms)
    }
    func voice(_ id: Int, from tick: Int) throws {
      for i in 0..<250 {
        try feed(id, tick + i, Array(speech[(480 * i)..<(480 * (i + 1))]))
      }
    }
    func probe(at t: Double) async throws -> Double? {
      guard let p = auto.nextProbe(at: t) else { return nil }
      let detected = try await verifier.check(p)
      try auto.complete(p, speechAt: detected)
      return detected
    }
    for t in 0..<300 { try feed(0, t, t == 179 ? tone : hum) }
    _ = try await probe(at: 3)
    let idle = auto.status(at: 3)
    guard let noise = idle.noiseDB, (-49 ... -46).contains(noise), idle.duration == nil,
      !fm.fileExists(atPath: scratch.path)
    else { throw Failure("Noise created a file") }
    print("Фон и щелчок без записи", noise, "дБFS")
    for t in 300..<600 { try feed(0, t, tone) }
    _ = try await probe(at: 6)
    guard auto.status(at: 6).duration == nil else { throw Failure("Steady tone triggered") }
    try voice(0, from: 600)
    guard let last = try await probe(at: 8.5), auto.status(at: 8.5).duration != nil else {
      throw Failure("Mic speech did not trigger")
    }
    for t in 850..<3800 {
      try feed(0, t, tone)
      if t >= 1150 && t % 150 == 0 { _ = try await probe(at: Double(t) / 100) }
    }
    try auto.advance(to: last + 29.99)
    guard auto.status(at: last + 29.99).finished.isEmpty else { throw Failure("Ended before 30s") }
    try auto.advance(to: last + 30.01)
    let batch = auto.status(at: last + 30.01)
    guard let a = batch.finished.first, batch.finished.count == 1, batch.duration == nil else {
      throw Failure("Noise extended recording")
    }
    let broken = AudioClip(
      folder: a.folder, started: a.started, directory: root,
      verifier: SpeechVerifier(folder: root.appendingPathComponent("missing")))
    do {
      _ = try await broken.save()
      throw Failure("Unexpected success with missing model")
    } catch {
      guard !(error is Failure),
        fm.fileExists(atPath: a.folder.appendingPathComponent("0.pcm").path)
      else { throw Failure("Lost recording on model error") }
    }
    guard let first = try await a.save() else { throw Failure("Speech lost") }
    print("Таймер и восстановление при ошибке модели проверены")
    auto.disconnect(0)
    // Simulate a false positive from the live model. The second check must remove it.
    for t in 3900..<4200 { try feed(1, t, tone) }
    guard let p = auto.nextProbe(at: 42) else { throw Failure("No probe") }
    try auto.complete(p, speechAt: 42)
    try auto.finish(at: 42)
    guard let rejected = auto.status(at: 42).finished.first,
      try await rejected.save() == nil, !fm.fileExists(atPath: rejected.folder.path),
      fm.fileExists(atPath: first.path)
    else { throw Failure("Incorrect noise rejection") }
    for t in 4200..<4800 {
      try feed(1, t, tone)
      if t % 150 == 149 { _ = try await probe(at: Double(t + 1) / 100) }
    }
    guard auto.status(at: 48).duration == nil,
      try fm.contentsOfDirectory(atPath: scratch.path).isEmpty
    else {
      throw Failure("Restarted on noise")
    }
    print("Удаление ложной автозаписи и ожидание речи проверены")
    try voice(1, from: 4800)
    guard try await probe(at: 50.5) != nil else { throw Failure("System speech did not trigger") }
    try auto.finish(at: 50.5)
    guard let b = auto.status(at: 50.5).finished.first, let second = try await b.save() else {
      throw Failure("Manual stop lost audio")
    }
    let media = try await Media(first)
    guard abs(media.duration - (last + 0.8 - 5.1)) < 0.1 else {
      throw Failure("Incorrect trimming")
    }
    let joined = try await Merge.save([first, second], in: root)
    let result = try await Media(joined)
    let other = try await Media(second)
    print(
      "Автозапись", media.duration, other.duration, "объединение", result.duration,
      result.tracks.map(\.label))
    guard result.tracks.count == 3, abs(result.duration - media.duration - other.duration) < 0.1,
      fm.fileExists(atPath: first.path), fm.fileExists(atPath: second.path)
    else { throw Failure("Invalid merge") }
    for track in result.tracks.suffix(2) {
      let reader = try PCMReader(result, track)
      guard let (_, pcm) = try await reader.next() else { throw Failure("No audio") }
      let midpoint = Int(media.duration * 16000)
      let early = pcm.prefix(midpoint - 1600).map { abs($0) }.max() ?? 0
      let late = pcm.dropFirst(midpoint + 1600).map { abs($0) }.max() ?? 0
      print(track.label, early, late)
      guard track.id == 1 ? (early > 0.1 && late < 0.005) : (early < 0.005 && late > 0.1) else {
        throw Failure("Wrong track alignment")
      }
    }
    try voice(0, from: 5100)
    guard let stale = auto.nextProbe(at: 53.5) else { throw Failure("Expected speech probe") }
    auto.disconnect(0)
    try auto.complete(stale, speechAt: 53.5)
    guard auto.status(at: 53.5).duration == nil, auto.status(at: 53.5).noiseDB == nil else {
      throw Failure("Late recognition after disconnect")
    }
    try voice(0, from: 5400)
    _ = try await probe(at: 56.5)
    guard auto.status(at: 56.5).duration != nil else { throw Failure("No restart after manual stop") }
    print("Повторный старт по речи после остановки проверен")
    try voice(1, from: 8000)
    _ = try await probe(at: 82.5)
    try auto.advance(to: 87)
    guard auto.status(at: 87).duration != nil else { throw Failure("Lost other source") }
    try auto.advance(to: 113)
    guard auto.status(at: 113).finished.count == 1 else { throw Failure("Expected stop") }
    print("Смена источника и общая пауза проверены")

    // A manual takeover must retain the same file, including silence and unverified audio.
    let hold = AutoSegments(root: scratch, directory: root, verifier: verifier, timeout: 15)
    let data = tone.withUnsafeBytes { Data($0) }
    let immediate = AutoSegments(root: scratch, directory: root, verifier: verifier, timeout: 15)
    try immediate.receive(id: 1, data: data, time: 1, rms: 0.2)
    guard let pending = immediate.nextProbe(at: 2) else { throw Failure("No pending probe") }
    try immediate.startManual(at: 3)
    try immediate.complete(pending, speechAt: 1)
    try immediate.receive(id: 1, data: data, time: 3, rms: 0.2)
    try immediate.advance(to: 20)
    guard immediate.status(at: 20).duration == 17 else { throw Failure("Manual start timed out") }
    try immediate.finish(at: 20)
    let now = immediate.status(at: 20)
    guard now.finished.count == 1, now.finished[0].verifier == nil else { throw Failure("Manual start rejected") }
    print("Ручной старт во время ожидания не зависит от проверки речи")
    try hold.receive(id: 1, data: data, time: 0, rms: 0.2)
    guard let start = hold.nextProbe(at: 1.5) else { throw Failure("Missing initial probe") }
    try hold.complete(start, speechAt: 1.5)
    try hold.receive(id: 1, data: data, time: 2.9, rms: 0.2)
    guard let staleProbe = hold.nextProbe(at: 3), hold.setDetection(false, at: 3),
      !hold.accepts(staleProbe) else { throw Failure("Stale probe after disarming") }
    try hold.advance(to: 30)
    try hold.receive(id: 1, data: data, time: 31.99, rms: 0.2)
    let held = hold.status(at: 32)
    guard held.duration == 32, held.finished.isEmpty, hold.nextProbe(at: 32) == nil else {
      throw Failure("Disarming stopped or restarted the recording")
    }
    try hold.finish(at: 32)
    let saved = hold.status(at: 32)
    guard saved.finished.count == 1, let url = try await saved.finished[0].save(),
      abs(try await Media(url).duration - 32) < 0.1 else { throw Failure("Manual tail lost") }
    guard !hold.setDetection(false, at: 33) else { throw Failure("Unexpected active segment") }
    print("Автозапись выключена без разрыва, сохранён весь файл с длинной паузой")

    let rearm = AutoSegments(root: scratch, directory: root, verifier: verifier, timeout: 15)
    try rearm.receive(id: 0, data: data, time: 1, rms: 0.2)
    guard let probe = rearm.nextProbe(at: 1.5) else { throw Failure("Expected probe") }
    try rearm.complete(probe, speechAt: 1.5)
    guard rearm.setDetection(false, at: 2), rearm.setDetection(true, at: 25) else {
      throw Failure("Rearming interrupted the recording")
    }
    try rearm.advance(to: 39.9)
    guard rearm.status(at: 39.9).duration != nil else { throw Failure("Old silence timer") }
    try rearm.advance(to: 40)
    guard rearm.status(at: 40).finished.count == 1 else { throw Failure("No timeout after rearming") }
    print("После повторного включения отсчёт тишины начинается заново")
  }
}
