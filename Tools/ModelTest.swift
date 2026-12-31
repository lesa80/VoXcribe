import Foundation

@main struct ModelTest {
  static func main() async throws {
    let suite = "ModelSetupTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    guard var plan = ModelSetup.firstLaunch(hasModels: false, defaults: defaults) else {
      fatalError("Missing initial offer")
    }
    precondition(ModelSetup.firstLaunch(hasModels: false, defaults: defaults) == nil)
    defaults.removePersistentDomain(forName: suite)
    precondition(ModelSetup.firstLaunch(hasModels: true, defaults: defaults) == nil)
    precondition(ModelSetup.firstLaunch(hasModels: false, defaults: defaults) == nil)
    precondition(plan.pending(excluding: []) == [.giga, .vad])
    plan.set(.giga, enabled: false)
    precondition(plan.selection.isEmpty)
    plan.set(.tiny, enabled: true)
    precondition(plan.pending(excluding: []) == [.tiny])
    plan.set(.vad, enabled: true)
    precondition(plan.pending(excluding: [.giga]) == [.vad, .tiny])
    precondition(Set(ModelSetup.order) == Set(SpeechModel.allCases))
    precondition(plan.pending(excluding: plan.selection).isEmpty)
    let existing = ModelSetup(installed: [.tiny, .giga], fromSettings: true)
    precondition(existing.fromSettings && existing.pending(excluding: [.tiny, .giga]).isEmpty)
    precondition(SpeechModel.afterRecording(defaults: defaults, fallback: .tiny) == [.tiny])
    SpeechModel.saveAfterRecording([.tiny, .vad, .giga], defaults: defaults)
    precondition(SpeechModel.afterRecording(defaults: defaults, fallback: .giga) == [.tiny, .giga])
    defaults.set(["retired", "tinyasr"], forKey: "afterRecordingModels")
    precondition(SpeechModel.afterRecording(defaults: defaults, fallback: .giga) == [.tiny])
    defaults.set(["retired"], forKey: "afterRecordingModels")
    precondition(SpeechModel.afterRecording(defaults: defaults, fallback: .giga) == [.giga])
    SpeechModel.saveAfterRecording([], defaults: defaults)
    precondition(SpeechModel.afterRecording(defaults: defaults, fallback: .giga).isEmpty)
    precondition(SpeechModel.tiny.recognitionLanguage(defaults: defaults) == "ru")
    defaults.set("uk", forKey: "tinyLanguage")
    precondition(SpeechModel.tiny.recognitionLanguage(defaults: defaults) == "uk")
    precondition(SpeechModel.giga.recognitionLanguage(defaults: defaults) == "ru")
    print("First launch, skip, dependencies and partial installation OK")
    for model in SpeechModel.allCases {
      let files = ModelAsset.list(model)
      precondition(!files.isEmpty && files.allSatisfy { $0.bytes > 0 })
      precondition(Set(files.map(\.relative)).count == files.count)
      precondition(
        model.folder.deletingLastPathComponent().standardizedFileURL
          == SpeechModel.root.standardizedFileURL)
    }
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: base) }
    if let fixture = ProcessInfo.processInfo.environment["TINYASR_ARCHIVES"] {
      let tiny = base.appendingPathComponent("TinyASR")
      defer { try? fm.removeItem(at: tiny) }
      let assets = ModelAsset.list(.tiny)
      let result = try await ModelStore.install(.tiny, at: tiny, files: assets, updating: false,
        stage: { _ in }, progress: { _ in }) { file, dest, _ in
          try FileManager.default.copyItem(at: URL(fileURLWithPath: fixture).appendingPathComponent(file.relative), to: dest)
        }
      precondition(result == .installed && SpeechModel.tiny.isComplete(in: tiny))
      print("TinyASR hashes, unpacking and installation OK")
    }
    let target = base.appendingPathComponent("VAD")
    let marker = target.appendingPathComponent("old")
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    try Data([42]).write(to: marker)
    let files = ModelAsset.list(.vad)
    for cancel in [false, true] {
      do {
        _ = try await ModelStore.install(
          .vad, at: target, files: files, updating: true, stage: { _ in }, progress: { _ in }
        ) { _, dest, _ in
          if cancel { throw CancellationError() }
          try Data([42]).write(to: dest)
        }
        fatalError("Invalid update accepted")
      } catch is CancellationError { precondition(cancel) } catch is Failure {
        precondition(!cancel)
      }
      let remaining = try fm.contentsOfDirectory(atPath: base.path)
      precondition(remaining == ["VAD"] && fm.fileExists(atPath: marker.path))
    }
    print("Catalog, canceled and corrupt updates OK")
    guard SpeechModel.vad.installed else { return }
    func update() async throws -> ModelStore.Result {
      try await ModelStore.install(
        .vad, at: target, files: files, updating: true, stage: { _ in }, progress: { _ in }
      ) { file, dest, _ in
        try FileManager.default.copyItem(
          at: SpeechModel.vad.folder.appendingPathComponent(file.relative), to: dest)
      }
    }
    let first = try await update()
    precondition(
      first == .installed && SpeechModel.vad.isComplete(in: target)
        && !fm.fileExists(atPath: marker.path))
    let second = try await update()
    precondition(second == .current)
    try Data([42]).write(to: target.appendingPathComponent(files[0].relative))
    let third = try await update()
    precondition(third == .installed && SpeechModel.vad.isComplete(in: target))
    print("Replacement, current version, repair OK")
  }
}
