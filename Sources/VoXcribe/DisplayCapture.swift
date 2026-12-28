import AppKit
import AVFoundation
import ScreenCaptureKit

struct ScreenTarget: Identifiable {
  let id: String
  let title: String
  let application: String?
  let bundleID: String?
  let filter: SCContentFilter
  var window: Bool { application != nil }
  var pixels: CGSize {
    let rect = filter.contentRect
    let scale = CGFloat(filter.pointPixelScale)
    return CGSize(width: rect.width * scale, height: rect.height * scale)
  }

  @MainActor static func available() async throws -> [Self] {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let current = ProcessInfo.processInfo.processIdentifier
    let own = content.applications.filter { $0.processID == current }
    guard !own.isEmpty else {
      throw Failure("Не удалось исключить окна VoXcribe. Обновите список источников.")
    }
    let displays = content.displays.enumerated().map { index, display in
      let monitor = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
      }
      let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
      return Self(id: "display-\(display.displayID)", title: "\(index + 1) · " + (monitor?.localizedName ?? "Дисплей"),
        application: nil, bundleID: nil, filter: filter)
    }
    let windows = content.windows.compactMap { window -> Self? in
      guard let owner = window.owningApplication, owner.processID != current, window.windowLayer == 0,
        window.frame.width >= 64, window.frame.height >= 48, window.isOnScreen else { return nil }
      let app = owner.applicationName
      let name = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let label = name.isEmpty ? "Окно \(window.windowID)" : name
      return Self(id: "window-\(owner.processID)-\(window.windowID)", title: app + " · " + label,
        application: app, bundleID: owner.bundleIdentifier.isEmpty ? nil : owner.bundleIdentifier,
        filter: SCContentFilter(desktopIndependentWindow: window))
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    return displays + windows
  }

  func configuration(size: CGSize, quality: ScreenQuality) -> SCStreamConfiguration {
    let config = SCStreamConfiguration()
    config.width = Int(size.width)
    config.height = Int(size.height)
    config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(quality.fps))
    config.queueDepth = 5
    config.scalesToFit = true
    config.preservesAspectRatio = true
    config.ignoreShadowsSingleWindow = true
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.showsCursor = quality.cursor
    if #available(macOS 15, *) { config.showMouseClicks = quality.clicks }
    // The recorder's Core Audio tap owns the system track, including any app filter.
    config.capturesAudio = false
    return config
  }
}

struct ScreenPlan {
  let target: ScreenTarget
  let quality: ScreenQuality
  var soundApp: String?
}

@MainActor final class DisplayCapture {
  let folder: URL
  private(set) var size: CGSize?
  private(set) var quality: ScreenQuality?
  private var active: (stream: SCStream, encoder: ScreenEncoder)?
  private var pending: Task<Void, Never>?
  private var journal = ScreenMovie()
  private var count = 0
  private var failed = false
  var onFailure: ((String) -> Void)?

  init(folder: URL) { self.folder = folder }

  func start(_ plan: ScreenPlan, recorder: Recorder) throws {
    guard active == nil, count < 4096 else { throw Failure("Завершите текущую запись экрана.") }
    let target = plan.target
    let format = quality ?? plan.quality
    let dimensions = size ?? format.dimensions(target.pixels)
    let config = target.configuration(size: dimensions, quality: format)
    count += 1
    let url = folder.appendingPathComponent(String(format: "%04d.screen.mp4", count))
    let encoder = try ScreenEncoder(url: url, name: target.title, lane: target.id,
      zero: recorder.screenZero, size: dimensions, quality: format)
    let stream = SCStream(filter: target.filter, configuration: config, delegate: encoder)
    try stream.addStreamOutput(encoder, type: .screen, sampleHandlerQueue: encoder.queue)
    quality = format
    size = dimensions
    active = (stream, encoder)
    encoder.interrupted = { [weak self] source, reason in
      Task { @MainActor [weak self] in
        guard let self, self.active?.encoder === source else { return }
        self.onFailure?(reason)
      }
    }
    Task { @MainActor [weak self] in
      guard self?.active?.stream === stream else { return }
      do {
        try await stream.startCapture()
        // A pause or a source switch may have overtaken startCapture.
        if self?.active?.stream !== stream { try? await stream.stopCapture() }
      } catch {
        guard self?.active?.stream === stream else { return }
        self?.onFailure?("Не удалось начать запись экрана. " + error.localizedDescription)
      }
    }
    encoder.checkStartup()
  }

  func stop(at seconds: Double) {
    guard let take = active else { return }
    active = nil
    take.stream.stopCapture { _ in }
    let previous = pending
    pending = Task { [self] in
      // Drain the encoder now. Commit journal entries in the order takes were started.
      let result: Result<VideoClip, Error>
      do { result = .success(try await take.encoder.finish(at: seconds)) }
      catch { result = .failure(error) }
      await previous?.value
      do {
        let clip = try result.get()
        journal.videoClips.append(clip)
        try JSONEncoder().encode(journal).write(to: folder.appendingPathComponent(Export.screenFile), options: .atomic)
      } catch {
        if case .failure = result { try? FileManager.default.removeItem(at: take.encoder.url) }
        failed = true
      }
    }
  }

  func waitForFiles() async throws -> Bool {
    await pending?.value
    if !journal.videoClips.isEmpty {
      try JSONEncoder().encode(journal).write(to: folder.appendingPathComponent(Export.screenFile), options: .atomic)
    }
    return !failed
  }
}
