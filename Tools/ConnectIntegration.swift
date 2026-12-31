import AppKit
import CryptoKit
import AVFoundation
import Foundation
import SwiftUI

// Compile with Tools/test-bridge.sh only. Private profile, synthetic tracks, no device input.
@main struct Integration {
  static func verifyAppUpdate(in folder: URL) throws {
    let archive = folder.appendingPathComponent("update.zip")
    let app = folder.appendingPathComponent("VoXcribe.app")
    let sha = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
    func stage(_ version: String = "0.20.0", digest: String? = nil) throws -> AppUpdate {
      let release = GitHubRelease(version: version, prerelease: true, zip: nil, dmg: nil, checksum: digest ?? sha)
      return try AppUpdate.prepare(archive: archive, release: release, app: app, installed: "0.19.0")
    }
    func version(_ url: URL) -> String? {
      let plist = url.appendingPathComponent("Contents/Info.plist")
      return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
    }
    precondition((try? stage(digest: String(repeating: "0", count: 64))) == nil)
    precondition((try? stage("0.18.0")) == nil && (try? stage("0.20.1")) == nil)
    let failed = try stage()
    do {
      try failed.install { _, _ in throw Failure("Test restart failure") }
      preconditionFailure("Missing rollback")
    } catch is Failure {}
    precondition(version(app) == "0.19.0")
    let stale = try stage()
    let update = try stage()
    try update.install { target, backup in
      precondition(version(target) == "0.20.0" && version(backup) == "0.19.0")
    }
    do {
      try stale.install { _, _ in preconditionFailure("Replaced a different installation") }
      preconditionFailure("Missing stale installation error")
    } catch is Failure {}
    precondition(version(app) == "0.20.0")
    print("PASS app update, checksum and version rejection, swap, backup, rollback and concurrent replacement")
  }

  @MainActor static func verifyUpdateManifest() async throws {
    let hash = String(repeating: "a", count: 64)
    let dmg = String(repeating: "b", count: 64)
    let json = #"{"version":"0.20.10","prerelease":true,"sha256":{"zip":"\#(hash)","dmg":"\#(dmg)"}}"#
    let url = GitHubRelease.manifestURL
    let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    func isManifest(_ request: URLRequest) -> Bool {
      request.url?.absoluteString.split(separator: "?").first == url.absoluteString[...]
    }
    var calls = 0
    var firstURL: URL?
    let release = try await GitHubRelease.fetch { request in
      calls += 1
      precondition(isManifest(request))
      precondition(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
      firstURL = request.url
      return (Data(json.utf8), ok)
    }
    precondition(calls == 1 && release.prerelease)
    _ = try await GitHubRelease.fetch { request in
      precondition(isManifest(request) && request.url != firstURL)
      return (Data(json.utf8), ok)
    }
    let suite = "VoXcribeUpdateTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var checks = 0
    let updates = GitHubUpdates(defaults: defaults) {
      checks += 1
      let version = checks == 1 ? "0.20.0" : "0.20.1"
      return try GitHubRelease.parseManifest(Data(json.replacingOccurrences(of: "0.20.10", with: version).utf8))
    }
    updates.checkIfDue()
    while updates.checking { await Task.yield() }
    precondition(updates.latest?.version == "0.20.0")
    updates.checkIfDue()
    precondition(!updates.checking)
    updates.checkIfDue(openingSettings: true)
    while updates.checking { await Task.yield() }
    precondition(checks == 2 && updates.latest?.newer(than: "0.20.0") == true)
    updates.automatic = false
    updates.checkIfDue(openingSettings: true)
    precondition(!updates.checking)
    updates.check()
    while updates.checking { await Task.yield() }
    precondition(checks == 3)
    print("PASS fresh manifest, settings refresh, daily interval, opt-out and manual check")
    precondition((try? release.updateInfo(installed: "0.20.9")) == "0.20.10 " + hash)
    precondition((try? release.updateInfo(installed: "0.21.0")) == "current")
    precondition(release.zip?.absoluteString == "https://github.com/lesa80/VoXcribe/releases/download/v0.20.10/VoXcribe-0.20.10.zip")
    precondition(release.dmg?.lastPathComponent == "VoXcribe-0.20.10.dmg")
    for malformed in ["{}", json + json, json + String(repeating: " ", count: 16384),
                      json.replacingOccurrences(of: "0.20.10", with: "0.20.10/../file"),
                      json.replacingOccurrences(of: "0.20.10", with: "0.020.10"),
                      json.replacingOccurrences(of: "true", with: "1"),
                      json.replacingOccurrences(of: hash, with: "invalid"),
                      json.replacingOccurrences(of: dmg, with: "")] {
      do {
        _ = try await GitHubRelease.fetch { request in
          precondition(isManifest(request))
          return (Data(malformed.utf8), ok)
        }
        preconditionFailure("Invalid manifest accepted")
      } catch is GitHubRelease.InvalidManifest {}
    }
    for offline in [false, true] {
      calls = 0
      let fallback = try await GitHubRelease.fetch { request in
        calls += 1
        if isManifest(request) {
          if offline { throw URLError(.timedOut) }
          return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        precondition(request.url?.host == "api.github.com")
        let releases = #"[{"tag_name":"v0.20.9","draft":false,"prerelease":true,"assets":[]}]"#
        return (Data(releases.utf8), ok)
      }
      precondition(calls == 2 && fallback.version == "0.20.9")
    }
    print("PASS latest.json single request, asset URLs, invalid data, HTTP and network fallback")
  }

  @MainActor static func verifyMicrophoneReplies(in folder: URL) async throws {
    let suite = "MicrophoneTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let dir = folder.appendingPathComponent("microphone-test")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for i in 0...1 {
      try Data(count: 48000 * 4).write(to: dir.appendingPathComponent("\(i).pcm"))
    }
    let file = try await Export(folder: dir, destination: .chosen(dir.appendingPathComponent("room.m4a"))).save()
    let media = try await Media(file)
    let mic = media.tracks.first { $0.label == "Микрофон" }!.id
    let system = media.tracks.first { $0.label == "Система" }!.id
    let files = Recordings(defaults: defaults)
    let live = LiveTranscript(binary: nil)
    let journal = dir.appendingPathComponent(LiveSpeech.journal)
    let replies = [
      LiveLine(id: UUID(), track: 1, name: "Система", start: 0.55, end: 1.1, text: "Ответ", draft: false),
      LiveLine(id: UUID(), track: 0, name: "Микрофон", start: 0, end: 0.5, text: "Вопрос", draft: false)
    ]
    var data = Data()
    for line in replies { data.append(try JSONEncoder().encode(line)); data.append(10) }
    try data.write(to: journal)
    let result = try await live.finishText(dir, file)
    guard let decoded = result.archive else { preconditionFailure("Missing live text") }
    let livePath = try files.textLocation(for: file)
    try decoded.save(decoded.original, to: livePath)
    try files.saveVersion(livePath, for: file, archive: decoded)
    precondition(files.transcript(file) == livePath)
    let saved = TranscriptArchive.read(livePath, text: try String(contentsOf: livePath), duration: media.duration)
    precondition(result.used && saved.versionName == "Во время записи")
    precondition(saved.segments.map(\.track) == [mic, system] && saved.segments.last?.end == media.duration)
    precondition(Transcription.textPath(for: file) != livePath)
    print("PASS live transcript recovery, order, mapped tracks, duration and separate refinement path")
    precondition(media.tracks.allSatisfy { !files.isOwnReply(track: $0.id, in: media) })
    files.setPersonalMicrophone(true, track: mic, in: media)
    files.setPersonalMicrophone(true, track: system, in: media)
    let restored = Recordings(defaults: defaults)
    precondition(restored.isOwnReply(track: mic, in: media))
    precondition(!restored.isOwnReply(track: system, in: media))
    precondition(!restored.isOwnReply(track: nil, in: media) && !restored.isOwnReply(track: 99, in: media))
    let labels = media.tracks.map { media.label(for: $0) }
    let chunks = [Chunk(time: 0, end: 0.4, track: mic, label: labels[mic], text: "привет"),
                  Chunk(time: 0.5, end: 0.9, track: system, label: labels[system], text: "ответ")]
    var archive = TranscriptArchive(engine: "test", duration: media.duration, segments: chunks)
    for normalized in [false, true] {
      if normalized {
        var aligned = chunks
        aligned[0].text = "Привет!"
        archive.aligned = aligned
        archive.alignedText = Chunk.render(aligned)
      }
      let doc = TranscriptDocument(archive: archive, text: archive.alignedText ?? archive.original,
                                   labels: labels, review: false)
      precondition(doc.rows.map { restored.isOwnReply(track: $0.track, in: media) } == [true, false])
    }
    do {
      let job = Transcription(files: files)
      let source = dir.appendingPathComponent("project.txt")
      let original = TranscriptArchive(engine: "test", duration: media.duration, segments: chunks)
      try original.save(original.original, to: source)
      files.add(file)
      files.noteText(source, for: file, paired: true)
      let plan = try files.inspectLegacy(files.current!)
      let managed = try await plan.run(in:dir,archive:false)
      files.finishMigration(managed,source:file,job:job)
      precondition(files.current?.projectID == managed.info.id)
      precondition(ProjectFolder.singleLineTitle("Новая ") == "Новая ")
      for separator in ["\n", "\r", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"] {
        precondition(ProjectFolder.singleLineTitle(" Новая \(separator) встреча ") == "Новая встреча")
        precondition(ProjectFolder.singleLineTitle("Встреча\(separator)Встреча") == "Встреча")
      }
      precondition(ProjectFolder.singleLineTitle("Раз два раз два") == "Раз два раз два")
      precondition((try? ProjectFolder.clean("  \r\n \u{2028} ")) == nil)
      try files.rename(managed.audio, to: "Новая встреча\nНовая встреча", job: job)
      let renamed = files.current!
      precondition(renamed.name == "Новая встреча" && renamed.id != managed.audio)
      let indexFile = dir.appendingPathComponent("catalog.sqlite")
      let index = RecordingIndex(indexFile)!
      let folder = files.projects[renamed.id]!
      let onDisk = try ProjectFolder.open(folder.root)
      precondition(onDisk.info.title == "Новая встреча" && folder.root.lastPathComponent.hasSuffix(" Новая встреча"))
      print("PASS single-line project name, pasted line breaks and duplicate title")
      precondition(index.change(add:[file.path]))
      precondition(index.change(add:[renamed.id.path],remove:[file.path],project:folder))
      let again = RecordingIndex(indexFile,readOnly:true)!
      precondition(again.load()?.map(\.0) == [renamed.id.path])
      let location = again.locations()[renamed.id.path]!
      precondition(location.locate(renamed.id)?.info.id == managed.info.id)
      let moved = try await Media(renamed.id)
      precondition(files.isOwnReply(track:mic,in:moved))
      let reopened = Recordings(defaults:defaults)
      precondition(reopened.clips.contains { $0.projectID == managed.info.id && $0.name == renamed.name })
      let paths = reopened.versions(renamed.id)
      precondition(paths.count == 2)
      let viewer = Transcription(files: reopened)
      reopened.add(renamed.id)
      reopened.playhead.move(to: 0.3, url: renamed.id)
      viewer.open(renamed.id, existing: true, asChat: false, version: paths[0], keepPlayback: true)
      for (step, index) in [0, 1, 0].enumerated() {
        if step > 0 { viewer.selectVersion(paths[index]) }
        for _ in 0..<200 where viewer.document == nil { try await Task.sleep(for: .milliseconds(10)) }
        precondition(viewer.document != nil && viewer.resultURL == paths[index])
        precondition(reopened.originalPath == paths[index] && reopened.transcript(renamed.id) == paths[1])
        precondition(reopened.playhead.position(renamed.id) == 0.3)
        if step == 0 { viewer.text += " черновик" }
        if step == 1 {
          precondition(!viewer.chat && !viewer.modified && viewer.pendingEdits(for: paths[0]))
          viewer.chat = true
        }
        if step == 2 { precondition(viewer.chat && viewer.modified && viewer.text.hasSuffix(" черновик")) }
      }
      let current = try ProjectFolder.open(folder.root)
      precondition(current.version(current.info.current) == paths[0])
      print("PASS version navigation, playback, drafts and default version")
      let external = dir.appendingPathComponent("Moved",isDirectory:true)
      try FileManager.default.moveItem(at:folder.root,to:external)
      precondition(location.locate(renamed.id)?.root.standardizedFileURL.path == external.standardizedFileURL.path)
      print("PASS project rename, reload, versions, microphone, UUID, SQLite, external move and bookmark")
    }
    let imported = try await Export(folder: dir, destination: .chosen(dir.appendingPathComponent("import.m4a")))
      .save(trackLabels: [0: "Вы", 1: "Участник"])
    let unknown = try await Media(imported)
    precondition(unknown.tracks.allSatisfy { !restored.isOwnReply(track: $0.id, in: unknown) })
    let second = dir.appendingPathComponent("other.m4a")
    try FileManager.default.copyItem(at: file, to: second)
    let other = try await Media(second)
    precondition(!restored.isOwnReply(track: mic, in: other))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: second, to: file)
    let replacement = try await Media(file)
    precondition(!restored.isOwnReply(track: mic, in: replacement))
    restored.setPersonalMicrophone(false, track: mic, in: media)
    precondition(!Recordings(defaults: defaults).isOwnReply(track: mic, in: media))
    restored.setPersonalMicrophone(true, track: mic, in: replacement)
    restored.forget([file])
    precondition(!Recordings(defaults: defaults).isOwnReply(track: mic, in: replacement))
    print("PASS shared microphone, personal replies, restoration, file isolation and removal")
  }

  @MainActor static func main() throws {
    _ = NSApplication.shared
    do {
      let regular = CGSize(width: 1200, height: 800)
      let large = CGSize(width: 2100, height: 1400)
      precondition(WorkspaceLayout.dialogSize(in: regular, minimumWidth: 550) == CGSize(width: 800, height: 720))
      precondition(WorkspaceLayout.dialogSize(in: large, minimumWidth: 550) == CGSize(width: 1400, height: 1260))
      precondition(WorkspaceLayout.dialogSize(in: regular, minimumWidth: 500, preferredHeight: 400).height == 400)
      let narrow = WorkspaceLayout.dialogSize(in: CGSize(width: 396, height: 480), minimumWidth: 530)
      precondition(narrow == CGSize(width: 372, height: 432))

      let window = WorkspaceWindow(contentRect: NSRect(x: 30, y: 80, width: 820, height: 540),
        styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
      window.center()
      let original = window.frame
      window.setScreenFill(true)
      precondition(window.fillsScreen && !window.isMovable && !window.styleMask.contains(.resizable))
      precondition(window.styleMask.contains(.miniaturizable) && window.frame == window.screen?.visibleFrame)
      let target = window.frame
      window.alphaValue = 0
      window.orderFrontRegardless()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      window.setFrameOrigin(NSPoint(x: target.minX + 4, y: target.minY))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
      precondition(window.frame == target)
      window.setFrame(target.insetBy(dx: 8, dy: 6), display: false)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
      precondition(window.frame == target)
      window.setScreenFill(false)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      window.orderOut(nil)
      precondition(!window.fillsScreen && window.isMovable && window.styleMask.contains(.resizable))
      precondition(window.frame == original)
      print("PASS workspace screen lock, frame restoration and adaptive dialogs")
    }
    do {
      let labels = ["Анна", "Илья", "Ирина"]
      let archive = TranscriptArchive(engine: "test", duration: 12, segments: [
        Chunk(time: 1, end: 9, track: 0, label: labels[0], text: "Первый голос"),
        Chunk(time: 2, end: 6, track: 1, label: labels[1], text: "Второй голос"),
        Chunk(time: 3, end: 5, track: 2, label: labels[2], text: "Третий голос")
      ])
      let doc = TranscriptDocument(archive: archive, text: archive.original, labels: labels, review: false)
      let clock = TranscriptPlayhead()
      let url = URL(fileURLWithPath: "/tmp/voice-focus.m4a")
      let focus = clock.focus
      clock.bind(doc, to: url)
      clock.move(to: 4, url: url)
      precondition(focus.hits.count == 3 && focus.chatHit?.row == 2 && doc.voiceID(for: focus.chatRow) == .track(2))
      focus.select(row: 0)
      precondition(clock.position(url) == 4 && focus.chatHit?.row == 0 && doc.voiceID(for: focus.chatRow) == .track(0))
      clock.move(to: 4.25, url: url)
      precondition(focus.chatRow == 0)
      focus.follow(turn: doc.voices[1].turns[0])
      precondition(focus.chatHit?.row == 1 && doc.voiceID(for: focus.chatRow) == .track(1))
      clock.move(to: 6, url: url)
      precondition(focus.chatRow == 0)
      focus.select(row: 2)
      precondition(focus.chatRow == 2 && focus.chatHit == nil)
      focus.follow()
      precondition(focus.chatRow == 0)
      clock.move(to: 10, url: url)
      precondition(focus.chatRow == nil && doc.voiceID(for: focus.chatRow) == nil)
      focus.select(row: 1)
      clock.bind(nil, to: nil)
      precondition(focus.chatRow == nil)
      print("PASS single chat and participant focus across overlapping voices, selection, jumps and document changes")
    }
    do {
      let hash = String(repeating: "a", count: 64)
      let releases = """
        [
          {"tag_name":"v1.0.0","draft":true,"prerelease":false,"assets":[]},
          {"tag_name":"v0.20.10","draft":false,"prerelease":true,"assets":[
            {"name":"VoXcribe-0.20.10.zip","state":"uploaded","digest":"sha256:\(hash)"},
            {"name":"VoXcribe-0.20.10.dmg","state":"uploaded"}]},
          {"tag_name":"v0.20.9","draft":false,"prerelease":false,"assets":[]},
          {"tag_name":"v9.0.0/invalid","draft":false,"prerelease":false,"assets":[]}
        ]
        """
      for (status, remaining, limited) in [(403, "0", true), (429, "0", true), (403, "9", false),
                                            (500, "0", false), (429, "", false), (200, "0", false)] {
        let response = HTTPURLResponse(url: GitHubRelease.project, statusCode: status, httpVersion: nil,
          headerFields: ["x-ratelimit-remaining": remaining])!
        do {
          _ = try GitHubRelease.parseResponse(Data(releases.utf8), response: response)
          precondition(status == 200)
        } catch {
          precondition(status != 200 && (error is GitHubRelease.PublicQuotaExceeded) == limited)
        }
      }
      print("PASS public API quota detection, other HTTP errors and last successful request")
      let release = try GitHubRelease.parse(Data(releases.utf8))
      precondition(release.prerelease && release.newer(than: "0.19.999"))
      precondition(release.version == "0.20.10" && !release.newer(than: "0.20.10"))
      precondition(release.page.absoluteString == "https://github.com/lesa80/VoXcribe/releases/tag/v0.20.10")
      precondition(release.zip?.absoluteString == "https://github.com/lesa80/VoXcribe/releases/download/v0.20.10/VoXcribe-0.20.10.zip")
      precondition(release.dmg?.lastPathComponent == "VoXcribe-0.20.10.dmg")
      precondition((try? release.updateInfo(installed: "0.20.9")) == "0.20.10 " + hash)
      precondition((try? release.updateInfo(installed: "0.21.0")) == "current")
      let bad = try GitHubRelease.parse(Data(releases.replacingOccurrences(of: hash, with: "invalid").utf8))
      precondition((try? bad.updateInfo(installed: "0.19.0")) == nil)
      precondition((try? GitHubRelease.parse(Data("[]".utf8))) == nil)
      let app = URL(fileURLWithPath: "/Applications/Мой O'Brien $HOME.app")
      let command = UpdateCommand.text(app: app)
      let script = UpdateCommand.source.absoluteString
        .replacingOccurrences(of: "github.com/lesa80/VoXcribe/blob/", with: "raw.githubusercontent.com/lesa80/VoXcribe/")
      precondition(command == #"(u=$(curl -qfsSL --proto '=https' \#(script)) && /bin/bash -c "$u" -- '/Applications/Мой O'\''Brien $HOME.app')"#)
      print("PASS single-line updater, source link and shell quoting")
      print("PASS GitHub pre-releases, numeric comparison, tag validation, digest and downgrade guard")
    }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    try verifyAppUpdate(in: folder)
    for address in ["*", "*.test", "http://insecure.test", "meet.test/room", "x@test", "meet.test?x"] {
      precondition((try? JitsiSite(host: address).validated()) == nil)
    }
    precondition((try? JitsiSite(name: "../file", host: "meet.test").validated()) == nil)
    let missing = try ConnectInstaller.updateIfNeeded()
    precondition(!missing && !ConnectInstaller.prepared)
    try ConnectInstaller.install(site: JitsiSite(host: "https://MEET.example.test/"))
    precondition(ConnectInstaller.site.key == "meet.example.test|meet.example.test")
    try ConnectInstaller.install(site: JitsiSite(host: "portal.example.test", embeddedHost: "video.example.test"))
    precondition(ConnectInstaller.site.key == "portal.example.test|video.example.test")
    print("PASS direct and embedded site settings")
    let embedded = ConnectInstaller.site
    precondition(!ConnectInstaller.hasTelemost)
    try ConnectInstaller.install(site: JitsiSite(), telemost: true)
    precondition(ConnectInstaller.site.host.isEmpty && ConnectInstaller.hasTelemost)
    precondition(ConnectInstaller.installedManifest?["host_permissions"] as? [String] == [ConnectInstaller.telemostPattern])
    try ConnectInstaller.install(site: embedded)
    let scripts = ConnectInstaller.installedManifest?["content_scripts"] as! [[String: Any]]
    precondition(ConnectInstaller.site == embedded && scripts.count == 4)
    precondition(scripts[2]["js"] as? [String] == ["video.js", "telemost.js", "adapter.js"])
    precondition(scripts[2]["matches"] as? [String] == [ConnectInstaller.telemostPattern])
    let teleSession = Session()
    let tele = teleSession.conference
    tele.options = ConnectOptions(available: true, monitor: false, backup: false)
    tele.telemostAuto = false
    tele.followsTelemost = true
    tele.setIgnoringJitsi(true)
    if ProcessInfo.processInfo.environment["VX_TELEMOST"] == "1" {
      try teleSession.recordingFolder.select(folder)
      teleSession.transcription.autoTranscribe = false
      tele.telemostSources = [.mine, .screen, .cameras]
      tele.telemostAuto = true
      try Data().write(to: folder.appendingPathComponent("browser-ready"))
      var renamed = false
      var checking = false
      let deadline = Date().addingTimeInterval(40)
      Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
        Task { @MainActor in
          if Date() > deadline {
            print("Timeout", tele.status, teleSession.problem ?? "")
            exit(1)
          }
          if tele.recording && !renamed && tele.videoCount == 3 {
            precondition(tele.isTelemost && tele.count == 3)
            tele.renameVoice("r-voice-1", to: "Анна")
            renamed = true
          }
          guard !checking, teleSession.phase == .idle, teleSession.exports.isEmpty,
            let url = teleSession.recordings.current?.id else { return }
          checking = true
          do {
            let media = try await Media(url)
            let labels = media.tracks.map { media.label(for: $0) }
            print("Telemost", labels)
            precondition(renamed && labels == ["Микс Телемоста", "Вы", "Анна", "Голос 2"])
            let project = try await MovieProject.load(url)
            precondition(Set(project.lanes.map(\.kind)) == [.mine, .screen, .cameras])
            let clips = try VideoJournal.read(url).journal.videoClips ?? []
            let cameras = clips.filter { $0.source == .cameras }
            precondition(cameras.count == 2 && cameras[1].audioSeconds - cameras[0].audioSeconds > 3)
            print("PASS Telemost auto-start → native bridge → renamed M4A tracks → reopened video project")
            exit(0)
          } catch {
            print(error)
            exit(5)
          }
        }
      }
      RunLoop.main.run()
      return
    }
    let testID = UUID().uuidString
    func sendTele(_ type: String, jitsi: Bool = false) throws {
      let event: [String:Any] = ["type":type, "n":1, "telemostEnabled":true,
        "version":ConnectInstaller.installedVersion!, "site":jitsi ? embedded.key : JitsiSite.telemost.key,
        "meeting":testID,
        "people":[["id":"r-voice-1", "role":"voice", "name":"Голос 1", "muted":false, "available":true]]]
      _ = tele.receive(try JSONSerialization.data(withJSONObject:event))
    }
    try sendTele("room")
    precondition(tele.connected && tele.isTelemost && tele.canStart && !tele.automatic)
    tele.renameVoice("r-voice-1", to: "Анна")
    try sendTele("room")
    try sendTele("end", jitsi: true)
    precondition(tele.connected && tele.people.first?.name == "Анна")
    try sendTele("end")
    precondition(!tele.connected)
    try sendTele("room")
    precondition(tele.people.first?.name == "Голос 1")
    tele.followsTelemost = false
    try sendTele("room")
    precondition(!tele.connected)
    tele.followsTelemost = true
    tele.setIgnoringJitsi(false)
    try ConnectInstaller.install(site: embedded, telemost: false)
    print("PASS Telemost opt-in, isolated room events, voice naming, reset and monitor switch")
    guard ConnectInstaller.prepared else { exit(6) }
    // A participant's identity and waveform must fit side by side before switching layouts.
    let row = LiveTrackRow(
      name: "Тестовый участник", subtitle: "Микрофон выключен", icon: "mic.slash.fill",
      color: .blue, bars: Waveform().bars
    ) { Text("—").frame(width: 88) }
    func rowHeight(_ width: CGFloat) -> Int {
      let image = ImageRenderer(content: row.frame(width: width)).cgImage
      return image?.height ?? 0
    }
    let compact = rowHeight(390)
    let wide = rowHeight(880)
    precondition(wide > 0 && compact > wide && rowHeight(559) == compact && rowHeight(560) == wide)
    print("PASS adaptive track row", compact, wide)
    let suite = "VoXcribeTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    do {
      let updates = GitHubUpdates(defaults: defaults)
      precondition(updates.automatic)
      updates.automatic = false
      let saved = GitHubUpdates(defaults: defaults)
      saved.checkIfDue()
      precondition(!saved.automatic && !saved.checking)
      let first = Recordings(defaults: defaults)
      precondition(first.includeArtifacts)
      first.includeArtifacts = false
      let next = Recordings(defaults: defaults)
      precondition(!next.includeArtifacts)
      next.includeArtifacts = true
      precondition(Recordings(defaults: defaults).includeArtifacts)
      print("PASS trash includes related files by default and remembers both choices")
      first.cleanupAfterMerge = true
      first.confirm = true
      precondition(first.cleanupAfterMerge && Recordings(defaults: defaults).cleanupAfterMerge)
    }
    let a = Device(id: 1, uid: "A", name: "Встроенный", isDefault: true)
    let b = Device(id: 2, uid: "B", name: "Наушники")
    let moved = Device(id: 3, uid: "A", name: a.name)
    let current = Device(id: 4, uid: "B", name: b.name, isDefault: true)
    func route(_ source: AudioRoute.Source, _ devices: [Device]) -> AudioRoute {
      AudioRoute(source, devices: devices, defaults: defaults)
    }
    precondition(route(.microphone, [b, a]).title == "Система (Встроенный)")
    precondition(route(.microphone, [moved, current]).selected == current)
    precondition(route(.output, [b]).selected == nil)
    AudioRoute.save(a, for: .microphone, defaults: defaults)
    precondition(route(.microphone, [current]).selected == nil)
    precondition(route(.microphone, [current, moved]).selected == moved)
    AudioRoute.save(b, for: .output, defaults: defaults)
    precondition(route(.meetingOutput, [a, b]).selected == b)
    AudioRoute.save(nil, for: .meetingOutput, defaults: defaults)
    precondition(route(.meetingOutput, [a, b]).selected == a)
    precondition(route(.output, [a, b]).selected == b)
    AudioRoute.save(a, for: .meetingOutput, defaults: defaults)
    AudioRoute.save(nil, for: .output, defaults: defaults)
    precondition(route(.output, [moved, current]).selected == current)
    precondition(route(.meetingOutput, [moved, current]).selected == moved)
    print("PASS default changes, unavailable devices, restored UIDs and independent meeting output")
    let clips = (0..<500).map { n in
      Clip(id: folder.appendingPathComponent("\(n).m4a"), date: Date(timeIntervalSince1970: 1700000000-Double(n/5)*86400))
    }
    let then = ProcessInfo.processInfo.systemUptime
    let grouped = RecordingSections(clips)
    let elapsed = ProcessInfo.processInfo.systemUptime - then
    precondition(grouped.days.flatMap { grouped.items[$0] ?? [] }.map(\.id) == clips.map(\.id))
    print("PASS grouping 500 clips in ms",elapsed*1000)
    let today = Calendar.current.startOfDay(for: Date())
    func sample(_ days: Int, _ hour: Int) -> Clip {
      let day = Calendar.current.date(byAdding: .day, value: -days, to: today)!
      return Clip(id: folder.appendingPathComponent("\(days)-\(hour).m4a"),
                  date: Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!)
    }
    let recent = sample(0, 9), oldest = sample(8, 13)
    let morning = sample(1, 8), evening = sample(1, 18)
    let mixed = RecordingSections([recent, oldest, morning, evening])
    precondition(mixed.days == ["Сегодня", morning.day, oldest.day] && morning.day != "Вчера")
    precondition(mixed.ordered.map(\.id) == [recent.id, evening.id, morning.id, oldest.id])
    precondition(mixed.items[morning.day]?.map(\.id) == [evening.id, morning.id])
    print("PASS newest projects first across migrated days and within a day")
    let dbURL = folder.appendingPathComponent("test.sqlite")
    do {
      let db = RecordingIndex(dbURL)!
      precondition(db.change(add:["A","B","A"],replace:true))
      db.update("B",.init(size:99,modified:Date(),date:Date(),seconds:3,source:"Test"))
    }
    let db = RecordingIndex(dbURL)!
    precondition(db.load()?.first?.1?.size == 99)
    precondition(db.load()?.map { $0.0 } == ["B","A"])
    precondition(db.change(remove:["B"]) && db.load()?.count == 1)
    do {
      let recorder = try Recorder(destination: folder)
      try recorder.setMeeting(names: [2: "Test"], mix: false, int16: true)
      recorder.resume()
      let audio = MeetingAudio()
      audio.route(.init(site: "meet.test", legacy: false, room: "room", token: "current",
        started: ProcessInfo.processInfo.systemUptime - 1, recorder: recorder, slots: ["guest": 2]))
      func packet(_ seq: Int, token: String = "current", age: Double = 0) -> BrowserEvent {
        BrowserEvent(type: "pcm", n: seq, site: "meet.test", meeting: "room", token: token,
          id: "guest", seq: seq, time: (Date().timeIntervalSince1970 - age) * 1000,
          pcm: Data(count: 4096).base64EncodedString())
      }
      audio.consume([packet(0), packet(1, token: "old"), packet(2), packet(3, age: 5)])
      audio.route(nil)
      audio.consume([packet(4)])
      let (meters, problem, batch) = audio.snapshot()
      let meter = meters["guest"]!
      precondition(problem == nil && batch == 4 && meter.packets == 2 && meter.late == 1 && meter.gaps == 1)
      try recorder.close()
      let export = AudioExportJob(folder: recorder.folder, destination: .automatic(Date(), directory: folder, prefix: "Test"))!
      AudioExportJob.store([export, export])
      precondition(AudioExportJob.restore().map(\.id) == [export.id])
      AudioExportJob.store([])
      try FileManager.default.removeItem(at: recorder.folder)
      print("PASS meeting batch, stale token, late packet, gap, export queue persistence")
    }
    let connectVersion = ConnectInstaller.installedVersion!
    let savedSite = ConnectInstaller.site
    func simulateInstall(_ version: String, limited: Bool = false) throws {
      var m = ConnectInstaller.installedManifest!
      m["version"] = version
      if limited { m["permissions"] = ["nativeMessaging"] }
      try JSONSerialization.data(withJSONObject: m).write(
        to: ConnectInstaller.folder.appending(path: "manifest.json"), options: .atomic)
    }
    try simulateInstall("99.0.0")
    let downgraded = try ConnectInstaller.updateIfNeeded()
    precondition(!downgraded && ConnectInstaller.installedVersion == "99.0.0")
    try simulateInstall("1.4.0", limited: true)
    precondition((try? ConnectInstaller.updateIfNeeded()) == nil)
    precondition(ConnectInstaller.installedVersion == "1.4.0")
    try ConnectInstaller.install(site: savedSite)
    try simulateInstall("1.5.0")
    let session = Session()
    precondition(ConnectInstaller.installedVersion == connectVersion && ConnectInstaller.site == savedSite)
    let redundant = try ConnectInstaller.updateIfNeeded()
    precondition(!redundant && session.conference.updateError.isEmpty)
    print("PASS Connect auto-update on launch, saved domains, no first install, permission expansion or downgrade")
    try session.recordingFolder.select(folder)
    session.conference.editSite(true)
    session.conference.draft.name = "Команда"
    session.conference.install()
    precondition(ConnectInstaller.site.title == "Команда")
    let files = session.recordings
    let job = session.transcription
    precondition(!session.hasActiveRecording && files.clips.isEmpty)
    // Exercise the two regular inputs without creating a Recorder or touching devices.
    precondition(session.recordingCommand == .start && !session.allows(.stop))
    session.perform(.stop)
    precondition(session.phase == .idle && session.updateBlocker == nil)
    files.exporting = true
    precondition(session.updateBlocker != nil)
    files.exporting = false
    job.phase = .running
    precondition(session.updateBlocker != nil)
    job.phase = .idle
    for phase in [Phase.recording, .paused, .preparing, .saving] {
      session.phase = phase
      precondition(session.updateBlocker != nil)
    }
    print("PASS update guards during recording, saving, export and transcription")
    session.phase = .recording
    precondition(session.hasActiveRecording)
    precondition(session.recordingCommand == .pause && session.allows(.stop))
    job.showLive()
    precondition(files.showingLive && files.current == nil)
    job.showLive()
    precondition(files.showingLive && files.current == nil && !job.showing)
    let host = NSHostingView(rootView: Widget(state: session))
    func layout(_ width: CGFloat, _ height: CGFloat) {
      host.frame = NSRect(x: 0, y: 0, width: width, height: height)
      host.layoutSubtreeIfNeeded()
    }
    do {
      let workspace = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 580),
        styleMask: [.titled, .miniaturizable], backing: .buffered, defer: true)
      session.recorderWidgetEnabled = false
      session.recorderWidgetCompact = false
      let panel = RecorderWindow(state: session)
      session.recorderSidebarCompact = true
      layout(396, 480)
      layout(1320, 790)
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(panel.window == nil)
      session.recorderSidebarCompact = false
      session.recorderWidgetEnabled = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      guard let detached = panel.window else { preconditionFailure("Missing recorder window") }
      precondition(detached.parent == nil && detached.isVisible)
      precondition(detached is NSPanel && detached.styleMask.contains(.nonactivatingPanel))
      precondition(!detached.styleMask.contains(.miniaturizable) && !detached.hidesOnDeactivate && !detached.canHide)
      precondition(!detached.isOpaque && detached.backgroundColor.alphaComponent == 0)
      precondition(detached.collectionBehavior.contains(.stationary))
      precondition(session.recorderWidgetEnabled)
      precondition(detached.level == .floating && detached.collectionBehavior.contains(.canJoinAllSpaces))
      workspace.makeKeyAndOrderFront(nil)
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(workspace.isVisible && panel.window === detached && detached.isVisible)
      workspace.miniaturize(nil)
      RunLoop.main.run(until: Date().addingTimeInterval(0.8))
      precondition(workspace.isMiniaturized && detached.isVisible)
      workspace.present(fromDock: true)
      RunLoop.main.run(until: Date().addingTimeInterval(0.8))
      precondition(workspace.isVisible && !workspace.isMiniaturized && detached.isVisible)
      workspace.present()
      precondition(!workspace.isMiniaturized)
      workspace.orderOut(nil)
      workspace.present(fromDock: true)
      precondition(workspace.isVisible && panel.window === detached && detached.isVisible)
      precondition(session.phase == .recording && files.showingLive)
      print("PASS Dock restores minimized and closed workspace with independent widget during recording")
      workspace.orderOut(nil)
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.isVisible)
      let frame = detached.frame
      session.recorderSidebarCompact = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame == frame && !session.recorderWidgetCompact)
      session.recorderSidebarCompact = false
      session.recorderWidgetCompact = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame.height == RecorderControls.stripHeight)
      precondition(detached.frame.maxY == frame.maxY && detached.level == .floating)
      precondition(session.phase == .recording && files.showingLive)
      session.recorderWidgetCompact = false
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame == frame && !session.recorderSidebarCompact)
      session.recorderWidgetCompact = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      let screen = detached.screen!.visibleFrame
      detached.setFrameOrigin(NSPoint(x: screen.minX + 12, y: screen.minY + 8))
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      let strip = detached.frame
      session.liveWidget = .chat
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      let chatHeight = detached.frame.height
      precondition(chatHeight > 260 && session.phase == .recording)
      session.liveWidget = .captions
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame.height < chatHeight && detached.frame.minY >= screen.minY)
      session.liveWidget = .chat
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame.height == chatHeight)
      session.liveWidget = .closed
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame == strip && session.recorderWidgetCompact)
      print("PASS live chat, captions, independent heights and return to strip")
      session.recorderWidgetCompact = false
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame.minY >= screen.minY && detached.frame.height == frame.height)
      detached.setFrameOrigin(NSPoint(x: screen.minX + 50, y: screen.minY + 20))
      session.recorderWidgetCompact = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(detached.frame == strip && !session.recorderSidebarCompact)
      session.recorderWidgetEnabled = false
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(!detached.isVisible && !workspace.isVisible)
      session.recorderWidgetEnabled = true
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(panel.window?.isVisible == true && panel.window?.level == .floating)
      precondition(panel.window?.frame == strip)
      panel.window?.performClose(nil)
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      precondition(panel.window == nil && !session.recorderWidgetEnabled)
      precondition(session.phase == .recording && files.showingLive)
      print("PASS floating widget toggle, independent modes, strip position and dismissal without interrupting recording")
    }
    session.sources = [false, true]
    let signal = session.meters
    signal.updateSystemAudio(rms: 0, enabledAt: 10, now: 14.99)
    precondition(!signal.waitingForSystemAudio)
    signal.updateSystemAudio(rms: 0, enabledAt: 10, now: 15)
    precondition(signal.waitingForSystemAudio)
    layout(1440, 780)
    signal.updateSystemAudio(rms: 0.00001, enabledAt: 10, now: 16)
    precondition(!signal.waitingForSystemAudio)
    signal.updateSystemAudio(rms: 0, enabledAt: 10, now: 20.99)
    precondition(!signal.waitingForSystemAudio)
    signal.updateSystemAudio(rms: 0, enabledAt: 10, now: 21)
    precondition(signal.waitingForSystemAudio)
    session.perform(.pause)
    precondition(!signal.waitingForSystemAudio && session.sources[1])
    print("PASS system audio warning, quiet signal return and pause")
    precondition(session.phase == .paused && session.hasActiveRecording)
    precondition(session.recordingCommand == .resume && session.allows(.stop))
    session.perform(.pause)
    precondition(session.phase == .paused)
    print("PASS tray actions, paused stop and stale commands")
    layout(942, 630)
    job.backToList()
    precondition(!files.showingLive && session.hasActiveRecording)
    layout(960, 800)
    job.showLive()
    session.reset()
    precondition(!session.hasActiveRecording && !files.showingLive)
    let named = Clip(id: folder.appendingPathComponent("2026-12-23 09-07-05 План отдела.m4a"), date: Date())
    precondition(named.mergeTime == "Начало 23.12.2026 в 09:07:05")
    for name in ["previous.m4a", "2026-02-30 10-00-00 Импорт.mp3"] {
      let imported = Clip(id: folder.appendingPathComponent(name), date: Date())
      precondition(imported.mergeTime.hasPrefix("Файл создан "))
    }
    print("PASS merge times distinguish start from file creation")
    let saved = folder.appendingPathComponent("previous.m4a")
    files.add(saved)
    let transcript = folder.appendingPathComponent("previous.txt")
    try Data("test".utf8).write(to: transcript)
    files.noteText(transcript, for: saved)
    guard let selected = files.current, selected.id == saved, selected.done else { preconditionFailure("Missing project transcript") }
    job.open(selected.id, existing: selected.done)
    precondition(job.phase == .preparing && session.mayPreviewTracks)
    job.showLive()
    let savedRow = FileRow(m: files, job: job, clip: selected)
    precondition(job.phase == .idle && files.showingLive && !savedRow.selected)
    job.backToList()
    precondition(!files.showingLive && savedRow.selected && files.current?.id == saved)
    job.showLive()
    files.select(selected)
    precondition(!files.showingLive && savedRow.selected && files.current?.id == saved)
    job.showLive()
    files.chooseMany()
    job.showLive()
    precondition(!files.showingLive && files.chosen.isEmpty && !savedRow.selected)
    files.select(selected)
    precondition(savedRow.selected)
    files.select(selected)
    precondition(!savedRow.selected)
    print("PASS live recording highlight, return to previous project and multi-selection")
    let window = WorkspaceWindow(contentRect: NSRect(x: 0, y: 0, width: 944, height: 578),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.session = session
    window.configureWindowShadows()
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    panel.hasShadow = true
    for keyWindow in [window, panel, window] {
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: keyWindow)
      precondition(window.hasShadow)
    }
    precondition(!panel.hasShadow)
    print("PASS main shadow survives panel focus changes")
    session.showingSettings = true
    let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    job.setup = ModelSetup(fromSettings: true)
    window.sendEvent(esc)
    precondition(job.setup == nil && session.showingSettings && files.multi)
    window.sendEvent(esc)
    precondition(!session.showingSettings && files.multi)
    files.search = true
    files.query = "previous"
    window.sendEvent(esc)
    precondition(!files.search && files.query.isEmpty && files.multi)
    window.sendEvent(esc)
    precondition(!files.multi && files.current?.id == saved)
    print("PASS Esc closes setup, settings, search and multi-selection in order")
    files.projectFocus = true
    job.showAudio(selected)
    precondition(job.inEditor && files.editing != nil)
    files.editing?.saving = true
    window.sendEvent(esc)
    precondition(files.editing != nil)
    files.editing?.saving = false
    files.exporting = true
    window.sendEvent(esc)
    precondition(files.editing != nil)
    files.exporting = false
    window.sendEvent(esc)
    precondition(!job.inEditor && files.current?.id == saved && files.projectFocus)
    window.sendEvent(esc)
    precondition(!files.projectFocus)
    files.videoFor = saved
    files.showMovie(saved)
    precondition(files.movieEditor != nil)
    window.sendEvent(esc)
    precondition(!job.inEditor && files.movieEditor == nil && files.current?.id == saved)
    files.videoFor = nil
    job.showing = true
    job.phase = .complete
    job.resultURL = transcript
    job.text = "draft"
    precondition(job.needsTranscriptSave)
    window.alphaValue = 0
    window.orderFrontRegardless()
    window.sendEvent(esc)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
    guard let saveSheet = window.attachedSheet else { preconditionFailure("Missing save prompt") }
    let cancel = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
      windowNumber: saveSheet.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    saveSheet.sendEvent(cancel)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
    precondition(window.attachedSheet == nil && job.showing && job.text == "draft")
    window.orderOut(nil)
    print("PASS Esc cancels save prompt without losing unsaved transcript text")
    job.text = ""
    precondition(!job.needsTranscriptSave)
    window.sendEvent(esc)
    precondition(!job.showing && job.resultURL == transcript)
    job.reset()
    job.showing = true
    job.phase = .running
    window.sendEvent(esc)
    precondition(!job.showing && job.phase == .running)
    job.phase = .idle
    session.phase = .recording
    job.showLive()
    window.sendEvent(esc)
    precondition(!files.showingLive && session.hasActiveRecording)
    session.reset()
    precondition(files.current?.id == saved)
    print("PASS Esc returns from audio, video, transcript and live tracks without stopping active jobs")
    files.forget([saved])
    print("PASS live row, pause, layouts, selection and bulk actions")
    session.transcription.autoTranscribe = false
    session.conference.options = ConnectOptions(
      available: true, automatic: false,
      launch: false, monitor: true, own: true, backup: false, mix: true, grace: 30)
    let wrong = session.conference.receive(Data(#"{"type":"room","n":0,"site":"stale.test|stale.test","meeting":"A151AD5F-E5BE-49CC-BA19-5F943543DB60","people":[]}"#.utf8))
    precondition(String(decoding: wrong, as: UTF8.self).contains("offline") && !session.conference.connected)
    let conference = session.conference
    let meetingID = UUID().uuidString
    func send(_ type: String, id: String? = nil) throws -> [String:Any] {
      let event: [String:Any] = ["type":type, "n":1, "version":connectVersion, "site":conference.site.key,
        "meeting":id ?? meetingID,
        "people":[["id":"self", "name":"Test", "muted":false, "available":true]]]
      let response = conference.receive(try JSONSerialization.data(withJSONObject:event))
      return try JSONSerialization.jsonObject(with:response) as! [String:Any]
    }
    precondition(Conference.safeTitle(".. /План: звонок\\команда") == "План звонок команда")
    precondition(Conference.safeTitle("https://example.test/room?auth=123") == "")
    precondition(Conference.safeTitle(String(repeating: "а", count: 300)).utf8.count <= 128)
    func oldProbe(_ supportsReload: Bool) throws -> [String:Any] {
      let event: [String:Any] = ["type":"status", "n":1, "version":"1.5.0", "site":conference.site.key,
        "canReload": supportsReload]
      let data = conference.receive(try JSONSerialization.data(withJSONObject:event))
      return try JSONSerialization.jsonObject(with:data) as! [String:Any]
    }
    let manualProbe = try oldProbe(false)
    precondition(manualProbe["reloadVersion"] == nil && conference.reloadNeeded)
    let status = try send("status")
    precondition(conference.online && status["canStart"] as? Bool == false)
    session.sources = [true, false]
    precondition(session.allows(.start) && !conference.canStart)
    let ready = try send("room")
    let deferred = try oldProbe(true)
    precondition(deferred["reloadVersion"] == nil && conference.connected)
    _ = try send("status")
    precondition(!conference.reloadNeeded)
    precondition(ready["canStart"] as? Bool == true && conference.recordingTitle == "Команда")
    precondition(!session.allows(.start) && !session.automatic && !session.capturing)
    precondition(session.recordingCommand == .startMeeting && session.allows(.startMeeting))
    session.perform(.start)
    session.setSpeechTrigger(0, enabled: true)
    session.primaryAction()
    _ = try send("start", id: UUID().uuidString)
    precondition(!session.capturing && !session.busy && conference.canStart)
    layout(396, 480)
    layout(354, 545)
    layout(842, 760)
    layout(1440, 820)
    _ = try send("end")
    precondition(session.allows(.start) && !conference.canStart)
    // Ignoring the integration releases an open room and persists without changing its options.
    conference.options.launch = true
    _ = try send("room")
    precondition(conference.connected && FileManager.default.fileExists(atPath: ConnectInstaller.launch.path))
    precondition(conference.followsJitsi)
    conference.followsJitsi = false
    precondition(conference.room == nil && !files.showingLive && session.allows(.start))
    precondition(!FileManager.default.fileExists(atPath: ConnectInstaller.launch.path))
    precondition(conference.ignoringJitsi && !Conference().followsJitsi)
    conference.setAuto(true)
    let ignored = try send("room")
    precondition(ignored["armed"] as? Bool == false && ignored["meeting"] as? Bool == false)
    precondition(ignored["canStart"] as? Bool == false && ignored["token"] == nil && ignored["video"] == nil)
    _ = try send("start")
    precondition(!session.capturing && session.canToggleSpeech && !session.meetingContext)
    conference.followsJitsi = true
    precondition(!conference.ignoringJitsi && Conference().followsJitsi)
    precondition(conference.options.automatic && FileManager.default.fileExists(atPath: ConnectInstaller.launch.path))
    conference.options.launch = false
    conference.setAuto(false)
    print("PASS ignoring Jitsi releases room, blocks browser start and preserves launch and auto settings")
    conference.options.available = false
    _ = try send("room")
    precondition(!conference.connected && session.allows(.start))
    conference.options.available = true
    func waitFor(_ condition: () -> Bool) {
      let deadline = Date().addingTimeInterval(5)
      while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
      }
      precondition(condition(), session.problem ?? "Timed out waiting for recorder")
    }
    func startOrdinary() throws -> Recorder {
      session.sources = [false, true]
      session.perform(.start)
      waitFor { session.phase == .recording }
      let rec = session.recorder!
      try Data(count: 48000).write(to: rec.folder.appendingPathComponent("1.pcm"))
      RunLoop.main.run(until: Date().addingTimeInterval(0.25))
      return rec
    }
    func endSyntheticMeeting() throws {
      try session.recorder!.appendMeeting(2, pcm: Data(count: 24000), at: 0)
      RunLoop.main.run(until: Date().addingTimeInterval(0.25))
      _ = try send("end")
    }
    session.showingSettings = true  // Don't open completed exports in the editor.
    conference.setAuto(true)
    let first = try startOrdinary()
    let busy = try oldProbe(true)
    precondition(busy["reloadVersion"] == nil)
    _ = try send("status")
    conference.setIgnoringJitsi(true)
    _ = try send("room")
    precondition(session.meetingOffer == nil && session.recorder === first && session.phase == .recording)
    conference.setIgnoringJitsi(false)
    _ = try send("room")
    precondition(session.meetingOffer == meetingID && session.recorder === first)
    session.resolveMeetingOffer(room: UUID().uuidString, switchToMeeting: true)
    precondition(session.recorder === first && !session.meetingRecording)
    session.resolveMeetingOffer(room: meetingID, switchToMeeting: false)
    _ = try send("room")
    precondition(session.meetingOffer == nil && session.recorder === first && conference.options.automatic)
    session.perform(.stop)
    _ = try send("room")
    precondition(session.phase == .idle && conference.canStart && conference.skipAutoStart)
    _ = try send("end")
    precondition(!conference.skipAutoStart)
    let second = try startOrdinary()
    session.perform(.pause)
    _ = try send("room")
    precondition(session.phase == .paused && session.meetingOffer == meetingID && session.recorder === second)
    session.showingSettings = false
    layout(396, 480)
    layout(842, 760)
    layout(1440, 900)
    session.showingSettings = true
    _ = try send("end")
    session.resolveMeetingOffer(room: meetingID, switchToMeeting: true)
    precondition(session.phase == .paused && session.recorder === second)
    _ = try send("room")
    session.resolveMeetingOffer(room: meetingID, switchToMeeting: true)
    precondition(session.meetingRecording && session.recorder !== second && session.elapsed == 0)
    let beforePause = session.recorder
    session.perform(.pause)
    let pausedProbe = try oldProbe(true)
    precondition(pausedProbe["reloadVersion"] == nil)
    _ = try send("status")
    print("PASS no Connect reload during an active room, ordinary recording or paused meeting")
    conference.video.sources = [.screen]
    precondition(session.phase == .paused && conference.videoCount == 0)
    session.perform(.resume)
    let resumed = try send("room")
    let config = resumed["video"] as? [String: Any]
    precondition(config?["sources"] as? [String] == ["screen"])
    precondition(session.phase == .recording && session.recorder === beforePause)
    conference.video.sources = []
    let onlyAudio = try send("room")
    let empty = onlyAudio["video"] as? [String: Any]
    precondition(empty?["sources"] as? [String] == [] && conference.videoCount == 0)
    precondition(onlyAudio["token"] as? String == resumed["token"] as? String)
    print("PASS paused selection, resume and disable last video source without changing audio token")
    try endSyntheticMeeting()
    waitFor { session.exports.isEmpty }
    precondition(session.problem == nil && files.clips.count == 3, session.problem ?? "Missing exports")
    precondition(files.clips.filter { FileManager.default.fileExists(atPath: Export.journalURL(for: $0.id).path) }.count == 1)
    print("PASS manual decline, repeated roster, stale decision, paused switch and separate files")
    if job.autoReady {
      session.appFilter.restricted = false
      session.sources = [false, true]
      session.setSpeechTrigger(1, enabled: true)
      waitFor { session.phase == .recording && session.waiting }
      precondition(session.allows(.recordNow) && session.speechTrigger(1) && !session.speechTrigger(0))
      let listening = session.recorder
      conference.setIgnoringJitsi(true)
      _ = try send("room")
      _ = try send("start")
      precondition(session.recorder === listening && session.waiting && session.automatic && !session.speechSuspended)
      conference.setIgnoringJitsi(false)
      _ = try send("room")
      conference.setIgnoringJitsi(true)
      precondition(!conference.ignoringJitsi)
      precondition(session.meetingRecording && session.speechEnabled && !session.canToggleSpeech)
      precondition(session.meetingOffer == nil && !session.allows(.recordNow))
      try endSyntheticMeeting()
      waitFor { session.phase == .recording && session.automatic && session.waiting }
      waitFor { session.exports.isEmpty }
      precondition(session.speechTrigger(1) && !session.speechTrigger(0))
      session.perform(.recordNow)
      precondition(session.manualContinuation && session.speechEnabled && session.hasActiveRecording)
      let manualRecorder = session.recorder!
      try manualRecorder.injectTestAudio()
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      session.perform(.stop)
      waitFor { session.phase == .recording && session.waiting && session.automatic }
      precondition(files.clips.count == 5 && session.problem == nil)
      // Start a deterministic active segment, then restore the silence detector.
      // The detector and model verification are exercised separately by AutoTest.
      let speechRecorder = session.recorder!
      try speechRecorder.startManualSegment()
      precondition(speechRecorder.setSpeechDetection(true))
      try speechRecorder.injectTestAudio()
      RunLoop.main.run(until: Date().addingTimeInterval(0.25))
      session.meter()
      precondition(session.automatic && session.hasActiveRecording)
      conference.setIgnoringJitsi(true)
      _ = try send("room")
      _ = try send("end")
      precondition(session.recorder === speechRecorder && session.automatic && session.hasActiveRecording)
      conference.setIgnoringJitsi(false)
      _ = try send("room")
      precondition(session.meetingRecording && session.recorder !== speechRecorder)
      precondition(session.meetingOffer == nil && session.speechSuspended && session.elapsed == 0)
      try endSyntheticMeeting()
      waitFor { session.phase == .recording && session.waiting && session.exports.isEmpty && session.pendingSaves == 0 }
      precondition(session.problem == nil && files.clips.count == 7)
      session.setSpeechTrigger(1, enabled: false)
      waitFor { session.phase == .idle }
      print("PASS both auto triggers, immediate manual start, active speech handoff and rearming")
    }
    conference.setAuto(false)
    waitFor { session.exports.isEmpty }
    files.forget(files.clips.map(\.id))
    session.showingSettings = false
    if job.autoReady {
      session.appFilter.restricted = false
      session.sources = [false, true]
      session.setSpeechTrigger(1, enabled: true)
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      precondition(session.automatic && session.waiting)
      _ = try send("room")
      precondition(session.speechSuspended && !session.automatic && conference.canStart)
      _ = try send("end")
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      precondition(!session.speechSuspended && session.automatic && session.waiting)
      session.setSpeechTrigger(1, enabled: false)
      precondition(session.phase == .idle)
      print("PASS speech waiting suspended and restored after leaving Jitsi")
    }
    session.sources = [true, false]
    let testTab = ProcessInfo.processInfo.environment["VX_TEST_TAB"] == "1"
    conference.video = VideoOptions(sources: [], quality: testTab ? 1080 : 720, fps: testTab ? 15 : 5)
    precondition(VideoOptions.restored().sources == conference.video.sources)
    conference.setAuto(true)
    print("PASS status, manual room, stale command, general lock, leave, disabled integration")
    try Data().write(to: folder.appendingPathComponent("browser-ready"))
    var seen = false
    var stopped = false
    var restarted = false
    var disabled = false
    var manual = false
    var checkingFiles = false
    let initialWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
    var sawSignal = false
    var liveStage = 0
    var changeTime = 0.0
    var resumedAt = 0.0
    var speakerCount = 0
    var liveRecorder: ObjectIdentifier?
    let allVideo = Set(VideoSource.allCases)
    let end = Date().addingTimeInterval(50)
    Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
      Task { @MainActor in
        if Date() > end {
          print("Timeout", session.conference.status, session.problem ?? "")
          exit(1)
        }
        guard !checkingFiles else { return }
        if session.meetingRecording {
          if !seen {
            precondition(conference.people.count == 1 && conference.people.first?.local == true)
            let active = session.recorder
            precondition(conference.video.sources.isEmpty && conference.videoCount == 0)
            conference.video.sources = allVideo
            precondition(session.recorder === active && session.phase == .recording)
            conference.setAuto(false)
            precondition(!session.autoEnabled && session.meetingRecording && session.recorder === active)
            layout(396, 480)
            conference.setAuto(true)
            precondition(session.autoEnabled && session.meetingRecording && session.recorder === active)
            print("PASS auto start before a guest joins, same meeting file after toggling auto")
            precondition(files.showingLive && session.hasActiveRecording && files.clips.isEmpty)
            job.backToList()
            precondition(!files.showingLive)
            session.conference.showStreams()
            precondition(files.showingLive)
            layout(1440, 820)
            precondition(
              !NSApp.windows.contains {
                !initialWindows.contains(ObjectIdentifier($0)) && $0.isVisible
              })
            seen = true
          }
          if session.conference.meters.values.filter({ $0.wave.bars.contains(where: { $0 > 0 }) })
            .count == 3
          {
            sawSignal = true
          }
          if !stopped && sawSignal && session.elapsed >= 1.6 && conference.videoCounts[.mine] != nil {
            print("PASS start without video and enable during meeting")
            stopped = true
            session.perform(.stop)
            precondition(!session.allows(.start) && !session.allows(.stop))
            precondition(session.autoEnabled && !session.meetingRecording)
            precondition(session.pendingAutoStop == .meeting && !session.canRecord)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
              precondition(!session.meetingRecording && session.pendingAutoStop == .meeting)
              session.resolveAutoStop(disable: false)
              precondition(session.autoEnabled && session.pendingAutoStop == nil)
            }
          } else if stopped && !files.clips.isEmpty && session.elapsed >= 1.7 && !disabled {
            restarted = true
            precondition(session.autoEnabled && session.conference.connected)
            disabled = true
            _ = session.conference.receive(
              Data(#"{"type":"stop","n":10,"version":"1.1.0","site":"portal.example.test|video.example.test"}"#.utf8))
            precondition(session.pendingAutoStop == .meeting && !session.meetingRecording)
            session.resolveAutoStop(disable: true)
            precondition(!session.autoEnabled && session.pendingAutoStop == nil)
            try! Data().write(to: folder.appendingPathComponent("manual-ready"))
          } else if disabled {
            precondition(!session.autoEnabled)
            manual = true
            let marker = folder.appendingPathComponent("toggle-video")
            if liveStage == 0 && FileManager.default.fileExists(atPath: marker.path) {
              guard let recorder = session.recorder else { preconditionFailure() }
              liveRecorder = ObjectIdentifier(recorder)
              changeTime = recorder.seconds
              precondition(conference.videoCounts[.screen] == 1 && conference.videoCounts[.cameras] == 2)
              precondition(conference.videoCounts[.speaker] == 1 && conference.videoCounts[.mine] == 1)
              speakerCount = conference.videoCounts[.speaker]!
              conference.video.sources = [.speaker]
              precondition(conference.videoCount == 1 && !conference.tabLive)
              liveStage = 1
            } else if liveStage == 1, let recorder = session.recorder, recorder.seconds > changeTime + 1.35 {
              precondition(ObjectIdentifier(recorder) == liveRecorder && conference.videoCount == speakerCount)
              resumedAt = recorder.seconds
              conference.video.sources = allVideo
              liveStage = 2
            } else if liveStage == 2, conference.videoCounts[.mine] == 1,
                      conference.videoCounts[.screen] == 1, conference.videoCounts[.cameras] == 2,
                      !testTab || conference.tabLive {
              precondition(session.recorder.map(ObjectIdentifier.init) == liveRecorder && session.phase == .recording)
              // Toggle twice before the next identical-token heartbeat.
              conference.video.sources.remove(.mine)
              conference.video.sources.insert(.mine)
              precondition(conference.videoCounts[.mine] == nil)
              liveStage = 3
            } else if liveStage == 3, conference.videoCounts[.mine] == 1 {
              liveStage = 4
              liveRecorder = nil
              try! Data().write(to: folder.appendingPathComponent("video-restored"))
              print("PASS source status, live switching and rapid off/on without audio restart")
            }
          }
        }
        if manual && session.phase == .idle && session.exports.isEmpty && !session.conference.connected {
          precondition(
            sawSignal && restarted && !session.autoEnabled && !session.hasActiveRecording && !files.showingLive && !job.inEditor
            && files.clips.count == 3 && files.clips.allSatisfy {
              $0.projectID != nil && $0.id.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} План отдела"#,
                options: .regularExpression) != nil
            } && session.allows(.start)
          )
          checkingFiles = true
          print("PASS manual stop, wait for decision, restart, browser stop, switch off, popup start, three files")
          guard let url = session.recordings.current?.id, url.path.hasPrefix(folder.path) else {
            print(session.problem ?? "No meeting file")
            exit(2)
          }
          do {
            for clip in files.clips {
              let json = Export.journalURL(for: clip.id)
              let data = try Data(contentsOf: json)
              let text = String(decoding: data, as: UTF8.self)
              let doc = try JSONSerialization.jsonObject(with: data) as! [String:Any]
              let tracks = doc["participantTracks"] as! [String:String]
              precondition(tracks.count == 3 && tracks["r-Anna"]?.contains("Anna") == true)
              precondition(text.contains("План / отдела") && text.contains("Тест") && text.contains("moderator"))
              precondition(!text.contains("must-not-export") && files.transcript(clip.id) == nil)
              precondition((doc["events"] as? [Any])?.isEmpty == false)
            }
            let urls = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(),
              includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasSuffix(".jitsi.mp4") }
            print("Video outputs", urls.count)
            let latest = files.clips.map(\.id).sorted { $0.path < $1.path }.last!
            let journal = try Data(contentsOf: Export.journalURL(for: latest))
            let doc = try JSONSerialization.jsonObject(with: journal) as! [String:Any]
            let clips = try JSONDecoder().decode([VideoClip].self, from: JSONSerialization.data(
              withJSONObject: doc["videoClips"] ?? []))
            let sources = Set(clips.map(\.source))
            var expected: Set<VideoSource> = [.speaker, .mine, .screen, .cameras]
            if testTab { expected.insert(.tab) }
            guard sources == expected,
              Set(clips.filter { $0.source == .cameras }.compactMap(\.participant)) == ["r-Anna", "r-Ivan"]
            else { print("Missing streams", sources); exit(8) }
            precondition(liveStage == 4)
            for kind in expected where kind != .speaker {
              let segments = clips.filter { $0.source == kind && (kind != .cameras || $0.participant == "r-Anna") }
              guard let before = segments.last(where: { $0.audioSeconds < changeTime }),
                    let after = segments.first(where: { $0.audioSeconds >= resumedAt - 0.1 }) else {
                print("Missing video interval", kind, segments, changeTime, resumedAt)
                exit(10)
              }
              let previous = AVURLAsset(url: Export.videoURL(for: latest, suffix: before.suffix))
              let duration = try await previous.load(.duration).seconds
              precondition(before.audioSeconds + duration < after.audioSeconds - 0.8)
              if kind == .mine { precondition(segments.filter { $0.audioSeconds >= resumedAt - 0.1 }.count == 2) }
            }
            precondition(!clips.contains { $0.source == .speaker && $0.audioSeconds >= changeTime })
            print("PASS independent MP4 intervals with audio offsets and an uninterrupted speaker")
            for item in clips {
              let file = Export.videoURL(for: latest, suffix: item.suffix)
              let asset = AVURLAsset(url: file)
              let streams = try await asset.loadTracks(withMediaType: .video)
              guard let track = streams.first, item.audioSeconds >= 0 else { exit(9) }
              let size = try await track.load(.naturalSize)
              if item.source == .tab {
                precondition(size.width <= 1920 && size.height <= 1080 && (item.audioSeconds < 2 || item.audioSeconds >= resumedAt - 0.1))
              } else if item.source == .screen {
                precondition(size == (testTab ? CGSize(width: 1600, height: 900) : CGSize(width: 1280, height: 720)))
              } else { precondition(size.width == 320 && size.height == 180) }
              let reader = AVAssetImageGenerator(asset: asset)
              _ = try await reader.image(at: .zero)
              let duration = try await asset.load(.duration)
              if item.source == .tab && item.audioSeconds < 2 {
                reader.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
                reader.requestedTimeToleranceAfter = reader.requestedTimeToleranceBefore
                let late = try await reader.image(at: CMTime(seconds: 9, preferredTimescale: 600))
                precondition(duration.seconds > 9 && late.actualTime.seconds > 8)
                print("PASS tab MP4", size, duration.seconds, late.actualTime.seconds)
              }
              if item.source == .speaker && duration.seconds > 2 {
                func color(_ image: CGImage) -> [UInt8] {
                  var rgba = [UInt8](repeating: 0, count: 4)
                  rgba.withUnsafeMutableBytes { bytes in
                    let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                      bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                  }
                  return rgba
                }
                reader.requestedTimeToleranceBefore = CMTime(seconds: 0.3, preferredTimescale: 600)
                reader.requestedTimeToleranceAfter = reader.requestedTimeToleranceBefore
                let first = color(try await reader.image(at: .zero).image)
                let final = color(try await reader.image(at: CMTime(seconds: 1.9, preferredTimescale: 600)).image)
                precondition(first[0] > first[2] && final[2] > final[0])
                print("PASS active speaker change in decoded video")
              }
            }
            print("PASS MP4 decode, speaker, local/remote cameras, bounded presentation and journal offsets")
            let project = try await MovieProject.load(latest)
            var selection = project.initial
            try await verifyUpdateManifest()
            try await verifyMicrophoneReplies(in: folder)
            let defaults = project.lanes.filter { selection.enabled.contains($0.id) }
            precondition(!defaults.isEmpty && defaults.allSatisfy { $0.kind == .screen || $0.kind == .speaker })
            precondition(project.lanes.filter { $0.kind == .cameras }.count == 2)
            selection.layout = .grid
            selection.height = 720
            selection.fps = 15
            selection.enabled = Set(project.lanes.filter { !$0.intervals.isEmpty }.prefix(4).map(\.id))
            precondition(selection.enabled.count == 4)
            let movie = try await MovieComposition.build(project, selection)
            let output = MovieExport.destination(for: latest)
            try await MovieExport.save(movie, to: output) { _ in }
            let assembled = try await Media(output)
            precondition(assembled.tracks.count == 1 && abs(assembled.duration - project.media.duration) < 0.12)
            let frame = try await AVAssetImageGenerator(asset: assembled.asset).image(at: .zero)
            precondition(frame.image.width == 1280 && frame.image.height == 720)
            print("PASS Jitsi capture → journal → four-source MP4 with audio")
            print("PASS per-file Jitsi metadata, track labels, role and excluded credentials")
            let media = try await Media(url)
            let labels = media.tracks.map { media.label(for: $0) }
            print(labels, media.duration)
            guard labels == ["Микс Jitsi", "Вы", "Anna", "Ivan"], media.defaultIDs == [1, 2, 3]
            else { exit(3) }
            precondition(media.tracks.filter { files.isOwnReply(track: $0.id, in: media) }.map(\.id) == [1])
            print("PASS only the explicit local Jitsi participant appears on the right")
            for (index, hz) in [(1, 220), (2, 440), (3, 880)] {
              let reader = try PCMReader(media, media.tracks[index], sampleRate: 48000)
              var n = 0
              var hits = 0
              while let chunk = try await reader.packet() {
                for x in chunk { if abs(x) > 0.01 { hits += 1 } }
                n += chunk.count
              }
              guard hits > 20000 else {
                print("No signal", hz, hits, n)
                exit(4)
              }
            }
            files.cleanupAfterMerge = false
            files.add(output)
            files.selection = [output, latest]
            files.combine(in: folder, job: job)
            while files.merging { try await Task.sleep(nanoseconds: 20_000_000) }
            guard let merged = files.current?.id, merged != latest, merged != output else {
              throw Failure(files.problem ?? "Missing merged project")
            }
            let joined = try await MovieProject.load(merged)
            await files.checkVideo(merged)
            precondition(files.videoFor == merged && joined.parts.count == clips.count + 1)
            precondition(files.hasArtifact(joined.journalFile.id, for: merged))
            precondition(joined.parts.allSatisfy { files.hasArtifact($0.url, for: merged) && $0.issue == nil })
            for (old, new) in zip(project.parts, joined.parts.dropFirst()) {
              let delta = new.interval!.range.lowerBound - old.interval!.range.lowerBound
              precondition(abs(delta - assembled.duration) < 0.001 && new.url != old.url)
            }
            print("PASS library merge, linked copies and shifted intervals for every Jitsi stream")
            print("PASS Chrome → Native Messaging → Swift → M4A")
            exit(0)
          } catch {
            print(error)
            exit(5)
          }
        }
      }
    }
    RunLoop.main.run()
  }
}
