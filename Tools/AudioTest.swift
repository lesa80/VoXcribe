import AVFoundation
import Foundation

// Use the production converter, writer and reader without opening any devices.
@main struct AudioTest {
  @MainActor static func main() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    let suite = "app.voxcribe.tests." + folder.lastPathComponent
    let defaults = UserDefaults(suiteName: suite)!
    let settings = RecordingFolder(defaults: defaults)
    let output = folder.appending(path: "Встречи и интервью", directoryHint: .isDirectory)
    let fm = FileManager.default
    if CommandLine.arguments.last == "--configure" {
      guard settings.isDefault else { throw Failure("Неправильная исходная папка") }
      try fm.createDirectory(at: output, withIntermediateDirectories: true)
      try settings.select(output)
      defaults.synchronize()
      return
    }
    defer { defaults.removePersistentDomain(forName: suite) }
    guard settings.url.path == output.path else { throw Failure("Выбранная папка не сохранилась") }
    let legacy = suite + ".old"
    defer { defaults.removePersistentDomain(forName: legacy) }
    defaults.setPersistentDomain(["theme": "system", "stopAfter": 15], forName: legacy)
    defaults.set("dark", forKey: "theme")
    SettingsMigration.run(defaults: defaults, source: legacy, target: suite)
    precondition(defaults.string(forKey: "theme") == "dark" && defaults.integer(forKey: "stopAfter") == 15)
    defaults.removeObject(forKey: "stopAfter")
    SettingsMigration.run(defaults: defaults, source: legacy, target: suite)
    precondition(defaults.object(forKey: "stopAfter") == nil)
    precondition(defaults.persistentDomain(forName: legacy)?["stopAfter"] as? Int == 15)
    let missing = folder.appending(path: "Недоступна", directoryHint: .isDirectory)
    do {
      try settings.select(missing)
      throw CocoaError(.fileWriteUnknown)
    } catch is Failure {}
    guard settings.url.path == output.path else { throw Failure("Потеряна выбранная папка") }
    let destination = settings.url
    try testSpeechSources(in: folder)
    try await EditingTest.run(in: folder)
    try await MeetingTest.run(in: folder)
    try await MovieTest.run(in: folder)
    try await LanguageTest.run(in: folder)
    try TranscriptTest.run(in: folder)
    let phrases = GigaAM.group([
      .init(frame: 1, token: "▁Прив"), .init(frame: 6, token: "ет"),
      .init(frame: 7, token: "!"), .init(frame: 11, token: "▁Как"),
      .init(frame: 18, token: "▁дела"), .init(frame: 41, token: "▁Хорошо"),
    ])
    precondition(phrases.map(\.text) == ["Привет!", "Как дела", "Хорошо"])
    precondition(phrases[1].start == 0.44)
    let labels = ["Микс", "Микрофон", "Система"]
    let transcript = Chunk.render([
      Chunk(time: 3.25, end: 4.0, track: 1, label: labels[1], text: "Ответ"),
      Chunk(time: 3.04, end: 5.0, track: 2, label: labels[2], text: "Вопрос"),
    ])
    let grouped = Chunk.render([
      Chunk(time: 0, end: 0.9, track: 1, label: labels[1], text: "Добрый день."),
      Chunk(time: 1.1, end: 1.4, track: 1, label: labels[1], text: "Начнём?"),
      Chunk(time: 1.3, end: 1.9, track: 2, label: labels[2], text: "Да."),
      Chunk(time: 1.6, end: 2.1, track: 1, label: labels[1], text: "Хорошо."),
    ])
    precondition(
      Chunk.parse(grouped, labels: labels).map(\.text) == [
        "Добрый день. Начнём?", "Да.", "Хорошо.",
      ])
    let turns = Chunk.parse(transcript, labels: labels)
    precondition(turns.map(\.track) == [2, 1] && turns.map(\.time) == [3.04, 3.25])
    precondition(Chunk.render(turns) == transcript)
    let old = Chunk.parse("[00:01:02] Микрофон — А\nБ\n\n[00:01:05] В", labels: labels)
    precondition(old.count == 2 && old[0].text == "А\nБ" && old[0].time == 62 && old[1].text == "В")
    precondition(
      Chunk.parse("Черновик без разметки", labels: []).first?.text == "Черновик без разметки")
    print("Разбиение по кадрам, порядок дорожек и чтение TXT проверены")
    settings.reset()
    guard RecordingFolder(defaults: defaults).isDefault else {
      throw Failure("Не удалось сбросить папку")
    }
    var pair = SourceWaveforms()
    var mic = Waveform()
    var system = Waveform()
    for i in 0..<100 {
      let quiet: Float = i % 5 == 0 ? 0.01 : 0.025
      let loud: Float = i % 7 == 0 ? 0.95 : 0.55
      pair.append([quiet, loud])
      mic.append(quiet)
      system.append(loud)
    }
    guard pair[0].bars == mic.bars, pair[1].bars == system.bars,
      pair[0].bars != pair[1].bars, pair[0].bars.last! > 0.6
    else {
      throw Failure("Волны влияют друг на друга")
    }
    pair.clear(0)
    guard pair[0].bars.allSatisfy({ $0 == 0 }), pair[1].bars == system.bars else {
      throw Failure("Отключение микрофона сбрасывает другую шкалу")
    }
    print("Независимые шкалы двух источников проверены")
    var wave = Waveform()
    for _ in 0..<3 {
      for level in [Float(0.45), 0.65, 0.85, 1.0] { wave.append(level) }
    }
    let loud = Array(wave.bars.suffix(4))
    guard loud[0] < loud[1], loud[1] < loud[2], loud[2] < loud[3], loud[3] < 1 else {
      throw Failure("Потеря динамики громкого сигнала")
    }
    for _ in 0..<Waveform.width { wave.append(0.018) }
    guard wave.bars.last! > 0.58 else { throw Failure("Не подстроена шкала тихой речи") }
    print("Громкий сигнал", loud, "тихая речь", wave.bars.last!)
    for _ in 0..<Waveform.width { wave.append(0) }
    guard wave.bars.allSatisfy({ $0 == 0 }) else { throw Failure("Ненулевой уровень в тишине") }
    for i in 0...1 {
      let channel = try Channel(folder.appendingPathComponent("\(i).pcm"))
      let rate = i == 0 ? 48000 : 44100
      let format = AVAudioFormat(
        standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(i + 1))!
      let n = rate / 100
      let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
      buf.frameLength = AVAudioFrameCount(n)
      for c in 0...i {
        for j in 0..<n {
          buf.floatChannelData![c][j] = 0.4 * sin(Float(j) * 2 * Float.pi * Float(5 + i) / Float(n))
        }
      }
      for t in 0..<300 {
        if i == 1 && (100..<200).contains(t) {
          channel.reset()
          continue
        }
        try channel.append(buf, at: Double(t) / 100)
      }
      let rms = channel.takeRMS()
      guard abs(rms - 0.4 / sqrt(2.0)) < 0.003, channel.takeRMS() == 0 else {
        throw Failure("Неверный уровень тестового тона")
      }
      try channel.finish()
    }
    let started = Date()
    let job = Export(folder: folder, destination: .automatic(started, directory: destination))
    try fm.moveItem(at: output, to: missing)
    do {
      _ = try await job.save()
      throw CocoaError(.fileWriteUnknown)
    } catch is Failure {}
    guard !fm.fileExists(atPath: output.path) else {
      throw Failure("Заново создан недоступный путь")
    }
    try fm.moveItem(at: missing, to: output)
    print("Сохранение настроек, сброс и недоступная папка проверены")
    let url = try await job.save()
    let original = try Data(contentsOf: url)
    let stem = url.deletingPathExtension().lastPathComponent
    let existingText = output.appendingPathComponent(stem + " (2).txt")
    try Data("test".utf8).write(to: existingText, options: .withoutOverwriting)
    let another = try await job.save()
    guard
      url.deletingLastPathComponent().standardizedFileURL.path == output.standardizedFileURL.path,
      stem.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} Запись$"#, options: .regularExpression) != nil, another.lastPathComponent == stem + " (3).m4a",
      try Data(contentsOf: url) == original, try Data(contentsOf: existingText) == Data("test".utf8)
    else { throw Failure("Ошибка автосохранения записи") }
    print("Автосохранение", url.lastPathComponent, another.lastPathComponent)
    let m = try await Media(url)
    guard abs(m.duration - 3) < 0.1, m.tracks.map(\.label) == ["Микс", "Микрофон", "Система"],
      m.defaultIDs == [1, 2]
    else { throw Failure("Неверная структура M4A") }
    for t in m.tracks {
      let reader = try PCMReader(m, t)
      guard let (_, pcm) = try await reader.next(), pcm.count > 46000 else {
        throw Failure("Обрезана дорожка")
      }
      let peak = [4000, 20000, 36000].map { k in pcm[k..<(k + 6000)].map { abs($0) }.max()! }
      print(t.label, peak)
      guard peak[0] > 0.1, peak[2] > 0.1, t.id == 2 ? peak[1] < 0.001 : peak[1] > 0.1 else {
        throw Failure("Ошибка синхронизации")
      }
    }
  }
}

private func testSpeechSources(in folder: URL) throws {
  let data = [Float](repeating: 0.2, count: 4800).withUnsafeBytes { Data($0) }
  for trigger in [0, 1] {
    let other = 1 - trigger
    let auto = AutoSegments(root: folder, directory: folder, timeout: 4)
    auto.setTriggers([trigger], at: 0)
    try auto.receive(id: other, data: data, time: 1.8, rms: 0.2)
    precondition(auto.nextProbe(at: 2) == nil)
    try auto.receive(id: trigger, data: data, time: 2, rms: 0.2)
    let stale = auto.nextProbe(at: 2.1)!
    precondition(stale.blocks.allSatisfy { $0.id == trigger })
    auto.setTriggers([other], at: 2.2)
    try auto.complete(stale, speechAt: 2.1)
    precondition(auto.status(at: 2.2).duration == nil && auto.nextProbe(at: 2.3) == nil)
    try auto.receive(id: other, data: data, time: 2.5, rms: 0.2)
    let live = auto.nextProbe(at: 2.6)!
    precondition(live.blocks.count == 1 && live.blocks[0].time == 2.5)
    try auto.complete(live, speechAt: 2.6)
    try auto.receive(id: trigger, data: data, time: 5.7, rms: 0.2)
    precondition(auto.nextProbe(at: 6) == nil)
    try auto.advance(to: 6.7)
    let clip = auto.status(at: 6.7).finished.first!
    for id in 0...1 {
      let bytes = try Data(contentsOf: clip.folder.appendingPathComponent("\(id).pcm"))
      precondition(bytes.range(of: data) != nil)
    }
    auto.setTriggers([0, 1], at: 7)
    for id in 0...1 { try auto.receive(id: id, data: data, time: 8.1, rms: 0.2) }
    precondition(Set(auto.nextProbe(at: 8.3)!.activity.keys) == [0, 1])
  }
  print("PASS independent speech triggers, stale results, timeout and both captured tracks")
}
