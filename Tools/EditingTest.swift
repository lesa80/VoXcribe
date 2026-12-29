import Foundation

enum EditingTest {
  static func run(in base: URL) async throws {
    for width: CGFloat in [426, 841, 842, 944, 1320, 2054] {
      let size = CGSize(width: width, height: 578)
      let layout = WorkspaceLayout(size: size, compact: false)
      guard layout.compact == (width < 842), WorkspaceLayout(size: size, compact: true).compact,
        layout.compact ? layout.sidebar == width :
          ((314...414).contains(layout.sidebar) && width - layout.sidebar >= 528)
      else { throw Failure("Неверная компоновка окна") }
    }
    for width: CGFloat in [842, 978, 1200, 2054] {
      for request: CGFloat in [10, 314, 413, 515, 750] {
        let size = CGSize(width: width, height: 640)
        let layout = WorkspaceLayout(size: size, compact: false, preferred: request)
        precondition(layout.sidebar == min(620, max(314, request), width - 528))
        precondition(WorkspaceLayout(size: size, compact: true, preferred: request).sidebar == width)
      }
    }
    guard WorkspaceLayout.menuWidth(639) == nil,
      WorkspaceLayout.menuWidth(640) == 210, WorkspaceLayout.menuWidth(1360) == 270,
      WorkspaceLayout.menuWidth(2000, preferred: 550) == 520,
      WorkspaceLayout.voiceWidth(629) == nil, WorkspaceLayout.voiceWidth(630) == 205,
      WorkspaceLayout.voiceWidth(720, preferred: 340) == 296
    else { throw Failure("Неверная ширина меню материалов") }
    precondition(WorkspaceLayout.voiceWidth(1300, preferred: 455) == 455)
    precondition(WorkspaceLayout.menuWidth(960, preferred: 453) == 453)
    precondition(WorkspaceLayout.menuWidth(960, preferred: 0) == 211)
    guard ProjectSection.resolve(nil, in: [.audio, .chat]) == .chat,
      ProjectSection.resolve(.documents, in: [.audio, .chat, .documents]) == .documents,
      ProjectSection.resolve(.normalized, in: [.audio, .chat]) == .chat,
      ProjectSection.resolve(.chat, in: [.audio, .video]) == .audio
    else { throw Failure("Не удалось выбрать доступный материал проекта") }
    var trimmed = EditTimeline(frames: 100)
    trimmed.edit(30..<50)
    trimmed.edit(5..<15, mute: 1)
    guard trimmed.editedFrame(forSource: 42) == 30, trimmed.sourceFrame(forEdited: 30) == 50,
      trimmed.sourceFrame(forEdited: 80) == 100,
      (0...80).allSatisfy({ trimmed.editedFrame(forSource: trimmed.sourceFrame(forEdited: $0)) == $0 })
    else { throw Failure("Позиция потеряна при переходе в монтаж") }
    print("Компоновки и граничные размеры окна проверены")
    let fm = FileManager.default
    let dir = base.appendingPathComponent("Монтаж")
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    let rate = 48000
    let mic = (0..<(3 * rate)).map { Float(sin(Double($0) * 0.079)) * 0.12 }
    let system = (0..<(3 * rate)).map { Float(sin(Double($0) * 0.111)) * 0.21 }
    for (index, data) in [mic, system].enumerated() {
      try data.withUnsafeBytes { Data($0) }.write(to: dir.appendingPathComponent("\(index).pcm"))
    }
    let source = try await Export(
      folder: dir, destination: .chosen(dir.appendingPathComponent("Источник.m4a"))
    ).save()
    let bytes = try Data(contentsOf: source)
    let audio = try await EditAudio.load(source)
    var timeline = EditTimeline(frames: audio.frames)
    func power(_ values: [Float]) -> Float { values.reduce(0) { $0 + $1 * $1 } }
    timeline.edit(0..<rate, mute: 0)
    guard power(try await audio.samples(audio.channels[0], timeline: timeline, range: 0..<rate)) == 0,
      power(try await audio.samples(audio.channels[1], timeline: timeline, range: 0..<rate)) > 0
    else { throw Failure("Ошибка заглушения") }
    timeline.edit(rate..<(rate * 2))
    guard timeline.count == audio.frames - rate else { throw Failure("Ошибка вырезания") }
    let copy = try await audio.save(timeline, range: 0..<timeline.count)
    let edited = try await Media(copy)
    guard edited.tracks.map(\.label) == ["Микс", "Микрофон", "Система"],
      abs(edited.duration - 2) < 0.1
    else { throw Failure("Ошибка экспорта") }
    let orphan = dir.appendingPathComponent("Источник — часть 1.txt")
    try Data("сохранить".utf8).write(to: orphan)
    let split = SplitPlan(audio: audio, timeline: timeline, cursor: rate)
    guard split.parts.map(\.range) == [0..<rate, rate..<timeline.count],
      split.parts.map(\.url.lastPathComponent) == [
        "Источник — часть 1 (2).m4a", "Источник — часть 2.m4a",
      ],
      split.parts.allSatisfy({ !fm.fileExists(atPath: $0.url.path) })
    else { throw Failure("Ошибка предпросмотра") }
    for part in split.parts {
      let result = try await audio.save(timeline, range: part.range, plannedURL: part.url)
      let media = try await Media(result)
      guard result == part.url, media.tracks.count == edited.tracks.count,
        abs(media.duration - 1) < 0.1
      else { throw Failure("Ошибка разделения") }
    }
    guard try Data(contentsOf: orphan) == Data("сохранить".utf8) else {
      throw Failure("Текст изменён")
    }
    guard try Data(contentsOf: source) == bytes else { throw Failure("Источник изменён") }
    print("Заглушение, вырезание, копия и разделение проверены")
    let note = dir.appendingPathComponent("Источник.txt")
    let a = dir.appendingPathComponent("Источник (2).txt")
    let b = dir.appendingPathComponent("Другой текст.txt")
    let journal = Export.journalURL(for: source)
    let keep = Export.journalURL(for: copy)
    for file in [note, a, b] { try Data("тест".utf8).write(to: file) }
    for file in [journal, keep] { try Data("{}".utf8).write(to: file) }
    let plan = try RecordingTrash(
      [source, copy],
      history: [source.path: [a.path, b.path, journal.path], copy.path: [note.path, keep.path], "/other": [note.path]])
    guard plan.artifacts.count == 4 else { throw Failure("Учитываются чужие файлы") }
    let merged = try await Merge.save([source, copy], in: dir)
    let video = dir.appendingPathComponent("Камера.jitsi.mp4")
    try Data("video".utf8).write(to: video)
    let cleanup = try RecordingTrash([copy, source], history: [
      source.path: [a.path, b.path, journal.path, video.path],
      copy.path: [a.path, keep.path, note.path], "/other": [note.path]
    ], merged: RecordingTrash.File(merged))
    let groups = cleanup.groupedArtifacts()
    guard cleanup.artifacts.count == 5, let first = groups[copy], let second = groups[source],
      Set(first.map(\.id)) == [a, keep], Set(second.map(\.id)) == [b, journal, video],
      first.filter(cleanup.isShared).map(\.id) == [a]
    else { throw Failure("Группировка связанных файлов нарушена") }
    var moved = [URL]()
    let preview = await cleanup.move(includeArtifacts: true) { moved.append($0) }
    guard preview.errors.isEmpty, preview.removed == [copy, source],
      moved.count == 7, Set(moved) == [copy, source, a, b, keep, journal, video]
    else { throw Failure("В Корзину попадает лишний файл или пропущен исходник") }
    try Data("changed".utf8).write(to: merged)
    moved.removeAll()
    let refused = await cleanup.move(includeArtifacts: true) { moved.append($0) }
    guard moved.isEmpty, !refused.errors.isEmpty else {
      throw Failure("Исходники нельзя удалять после замены результата")
    }
    let bin = dir.appendingPathComponent("Тестовая корзина")
    try fm.createDirectory(at: bin, withIntermediateDirectories: false)
    let result = await plan.move(includeArtifacts: true) { file in
      if file == copy { throw Failure("Защищено") }
      try fm.moveItem(at: file, to: bin.appendingPathComponent(file.lastPathComponent))
    }
    guard result.errors.count == 1, result.removed == [source], fm.fileExists(atPath: copy.path),
      fm.fileExists(atPath: note.path), !fm.fileExists(atPath: a.path),
      !fm.fileExists(atPath: b.path), !fm.fileExists(atPath: journal.path), fm.fileExists(atPath: keep.path)
    else { throw Failure("Ошибка обработки связанных файлов") }
    let mediaOnly = try RecordingTrash([copy], history: [copy.path: [note.path, keep.path]])
    let single = await mediaOnly.move(includeArtifacts: false) { file in
      try fm.moveItem(at: file, to: bin.appendingPathComponent(file.lastPathComponent))
    }
    guard single.removed == [copy], fm.fileExists(atPath: note.path), fm.fileExists(atPath: keep.path) else {
      throw Failure("Текст должен сохраниться")
    }
    print("Оба варианта удаления, независимые файлы, общие ссылки и частичный отказ проверены")
  }
}
