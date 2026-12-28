import AVFoundation
import CoreAudio
import Foundation

struct Device: Identifiable, Hashable {
  let id: AudioObjectID
  let uid: String
  let name: String
  var isDefault = false
  static func property<T>(
    _ id: AudioObjectID, _ key: AudioObjectPropertySelector, _ initial: T,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> T {
    var addr = AudioObjectPropertyAddress(
      mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    var value = initial
    _ = withUnsafeMutablePointer(to: &value) {
      AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
    }
    return value
  }
  static func list(input: Bool) -> [Device] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    let current = property(
      system,
      input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
      AudioObjectID(0))
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == 0, size > 0 else {
      return []
    }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == 0 else { return [] }
    var devices = [Device]()
    for id in ids {
      var streams = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams,
        mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
        mElement: 0)
      guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == 0, size > 0 else {
        continue
      }
      let uid = property(id, kAudioDevicePropertyDeviceUID, "" as CFString) as String
      guard !uid.isEmpty, !uid.hasPrefix("vox.capture.") else { continue }
      let dev = Device(
        id: id, uid: uid,
        name: property(id, kAudioObjectPropertyName, "Звук" as CFString) as String,
        isDefault: id == current)
      devices.insert(dev, at: id == current ? 0 : devices.count)
    }
    return devices
  }
}

private func checked(_ status: OSStatus, _ message: String) throws {
  if status != noErr { throw Failure("\(message) (Core Audio \(status))") }
}

private final class Input {
  private var tap: AudioObjectID = 0
  private var aggregate: AudioObjectID = 0
  private var device: AudioObjectID = 0
  private var proc: AudioDeviceIOProcID?
  private let ioQueue = DispatchQueue(label: "vox.capture", qos: .userInteractive)
  // One preallocated pool per input. Never wait for a disk write in the IO callback.
  func start(
    _ source: Device, mic: Bool, apps: [String]?,
    receive: @escaping (AVAudioPCMBuffer, UInt64) -> Void,
    overrun: @escaping () -> Void
  ) throws {
    device = source.id
    if !mic {
      let desc = try SystemTap.description(uid: source.uid, apps: apps)
      desc.name = "VoXcribe"
      desc.isPrivate = true
      desc.muteBehavior = .unmuted
      try checked(AudioHardwareCreateProcessTap(desc, &tap), "Нет доступа к системному звуку")
      let options: [String: Any] = [
        kAudioAggregateDeviceNameKey: "VoXcribe",
        kAudioAggregateDeviceUIDKey: "vox.capture." + UUID().uuidString,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [
          [kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
        ],
      ]
      try checked(
        AudioHardwareCreateAggregateDevice(options as CFDictionary, &aggregate),
        "Не удалось подключить выход")
      device = aggregate
    }
    var asbd = Device.property(
      device, kAudioDevicePropertyStreamFormat, AudioStreamBasicDescription(),
      scope: kAudioDevicePropertyScopeInput)
    guard asbd.mBytesPerFrame > 0, let format = AVAudioFormat(streamDescription: &asbd),
      format.sampleRate > 0
    else { throw Failure("Не удалось определить формат звука.") }
    let bpf = Int(asbd.mBytesPerFrame)
    let slots = DispatchSemaphore(value: 64)
    let pool = (0..<64).compactMap { _ in AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) }
    guard pool.count == 64 else { throw Failure("Не удалось создать буферы записи.") }
    var cursor = 0
    let processing = DispatchQueue(label: "vox.convert", qos: .userInitiated)
    self.processing = processing
    try checked(
      AudioDeviceCreateIOProcIDWithBlock(&proc, device, ioQueue) { _, input, stamp, _, _ in
        let first = input.pointee.mBuffers
        let frames = Int(first.mDataByteSize) / bpf
        guard frames > 0 else { return }
        guard frames <= 8192, slots.wait(timeout: .now()) == .success else {
          overrun()
          return
        }
        let out = pool[cursor]
        out.frameLength = AVAudioFrameCount(frames)
        let src = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let dst = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        guard src.count >= dst.count else {
          slots.signal()
          overrun()
          return
        }
        for i in 0..<dst.count {
          guard let a = src[i].mData, let b = dst[i].mData,
            src[i].mDataByteSize >= dst[i].mDataByteSize
          else {
            slots.signal()
            overrun()
            return
          }
          memcpy(b, a, Int(dst[i].mDataByteSize))
        }
        cursor = (cursor + 1) % pool.count
        let host = stamp.pointee.mHostTime
        processing.async {
          receive(out, host)
          slots.signal()
        }
      }, "Не удалось создать поток записи")
    try checked(AudioDeviceStart(device, proc), "Не удалось начать запись")
  }
  private var processing: DispatchQueue?
  func stop() {
    if let proc {
      AudioDeviceStop(device, proc)
      AudioDeviceDestroyIOProcID(device, proc)
      self.proc = nil
      ioQueue.sync {}
      processing?.sync {}
    }
    if aggregate != 0 {
      AudioHardwareDestroyAggregateDevice(aggregate)
      aggregate = 0
    }
    if tap != 0 {
      AudioHardwareDestroyProcessTap(tap)
      tap = 0
    }
  }
  deinit { stop() }
}

final class Channel {
  private let output: (Data, Double, Float) throws -> Void
  private var track: PCMTrack?
  private var converter: AVAudioConverter?
  static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
  private var energy: Double = 0
  private var sampleCount = 0
  var last: Double = 0
  init(output: @escaping (Data, Double, Float) throws -> Void) {
    self.output = output
  }
  convenience init(_ url: URL) throws {
    let track = try PCMTrack(url)
    self.init { data, time, _ in try track.append(data, at: time) }
    self.track = track
  }
  func reset() {
    converter = nil
    energy = 0
    sampleCount = 0
  }
  // Called on the serial writer queue so no buffer is split across meter updates.
  func takeRMS() -> Float {
    guard sampleCount > 0 else { return 0 }
    let rms = sqrt(energy / Double(sampleCount))
    energy = 0
    sampleCount = 0
    return rms.isFinite ? Float(rms) : 0
  }
  func append(_ input: AVAudioPCMBuffer, at time: Double) throws {
    if converter == nil || converter?.inputFormat != input.format {
      converter = AVAudioConverter(from: input.format, to: Self.format)
      converter?.downmix = true
    }
    guard let converter,
      let dest = AVAudioPCMBuffer(
        pcmFormat: Self.format,
        frameCapacity: AVAudioFrameCount(
          Double(input.frameLength) * 48000 / input.format.sampleRate + 256))
    else { throw Failure("Не удалось преобразовать звук.") }
    var sent = false
    var problem: NSError?
    let status = converter.convert(to: dest, error: &problem) { _, flag in
      if sent {
        flag.pointee = .noDataNow
        return nil
      }
      sent = true
      flag.pointee = .haveData
      return input
    }
    if let problem { throw problem }
    let n = Int(dest.frameLength)
    guard status != .error, n > 0, let buf = dest.floatChannelData?[0] else { return }
    last = ProcessInfo.processInfo.systemUptime
    var sum = 0.0
    for i in 0..<n {
      let sample = Double(buf[i])
      sum += sample * sample
    }
    energy += sum
    sampleCount += n
    try output(Data(bytes: buf, count: n * 4), time, Float(sqrt(sum / Double(n))))
  }
  func finish() throws {
    try track?.finish()
  }
}

final class Recorder {
  let startedAt = Date()
  let destination: URL
  let folder: URL
  private let queue = DispatchQueue(label: "vox.write", qos: .userInitiated)
  private var meetingFiles = [Int: PCMTrack]()
  private var meeting = MeetingManifest(mix: true)
  // Same origin and sparse PCM layout as the independent Core Audio tap.
  func setMeeting(names: [Int: String], mix: Bool, int16: Bool = false) throws {
    try queue.sync {
      guard names != meeting.names || mix != meeting.mix || int16 != meeting.int16 else { return }
      let next = MeetingManifest(names: names, mix: mix, int16: int16)
      try next.persist(folder)
      for i in names.keys where i >= 2 && meetingFiles[i] == nil {
        meetingFiles[i] = try PCMTrack(folder.appendingPathComponent("\(i).pcm"), int16: int16)
      }
      meeting = next
    }
  }
  func appendMeeting(_ id: Int, pcm: Data, at time: Double) throws {
    try queue.sync {
      guard let track = meetingFiles[id] else { throw Failure("Неизвестная дорожка встречи.") }
      try track.append(pcm, at: time)
    }
  }
  private var streams = [Int: Input]()
  private var channels = [Int: Channel]()
  private var origin: UInt64 = 0
  private var elapsed: Double = 0
  private var fault: String?
  private let segments: AutoSegments?
  init(destination: URL, automatic: Bool = false) throws {
    segments = automatic ? AutoSegments(root: Self.recovery, directory: destination) : nil
    self.destination = destination
    folder = Self.recovery.appendingPathComponent(UUID().uuidString)
    if automatic { return }
    try Export.checkSpace(Self.recovery.deletingLastPathComponent(), bytes: 0)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
  #if MICROPHONE_TEST
    static let recovery = FileManager.default.temporaryDirectory.appendingPathComponent(
      "VoXcribe-Test-" + UUID().uuidString)
    private(set) var measured = [Frame]()
  #else
    static var recovery: URL {
      URL.applicationSupportDirectory.appending(path: "VoXcribe/Recordings")
    }
  #endif
  var screenZero: Double { AVAudioTime.seconds(forHostTime: origin) - elapsed }
  var seconds: Double {
    elapsed + (origin == 0 ? 0 : AVAudioTime.seconds(forHostTime: mach_absolute_time() - origin))
  }
  private var detectorClock: DispatchSourceTimer?
  func resume() {
    guard origin == 0 else { return }
    origin = mach_absolute_time()
    guard segments != nil else { return }
    let clock = DispatchSource.makeTimerSource(queue: queue)
    clock.setEventHandler { [weak self, origin, elapsed] in
      guard let self, let segments = self.segments else { return }
      self.advance(
        segments, at: elapsed + AVAudioTime.seconds(forHostTime: mach_absolute_time() - origin))
    }
    clock.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
    detectorClock = clock
    clock.resume()
  }
  func pause() {
    detectorClock?.cancel()
    detectorClock = nil
    let end = seconds
    for id in Array(streams.keys) { disable(id) }
    elapsed = end
    origin = 0
  }
  func disable(_ id: Int) {
    streams.removeValue(forKey: id)?.stop()
    queue.sync {
      channels[id]?.reset()
      segments?.disconnect(id)
    }
  }
  func enable(_ id: Int, device: Device, apps: [String]? = nil) throws {
    if streams[id] != nil { return }
    let channel = try queue.sync { () -> Channel in
      if let c = channels[id] { return c }
      let c: Channel
      if let segments {
        #if MICROPHONE_TEST
          let sample: (Data, Double, Float) -> Void = { [weak self] data, time, rms in
            self?.measured.append(Frame(data: data, time: time, rms: rms))
          }
        #endif
        c = Channel { data, time, rms in
          #if MICROPHONE_TEST
            sample(data, time, rms)
          #endif
          try segments.receive(id: id, data: data, time: time, rms: rms)
        }
      } else {
        c = try Channel(folder.appendingPathComponent("\(id).pcm"))
      }
      channels[id] = c
      return c
    }
    let src = Input()
    let base = origin
    let offset = elapsed
    try src.start(
      device, mic: id == 0, apps: apps,
      receive: { [weak self] buffer, stamp in
        let t = stamp == 0 ? mach_absolute_time() : stamp
        let time = offset + AVAudioTime.seconds(forHostTime: t > base ? t - base : 0)
        self?.queue.sync {
          guard self?.fault == nil else { return }
          do { try channel.append(buffer, at: time) } catch {
            self?.fault = error.localizedDescription
          }
        }
      },
      overrun: { [weak self] in
        self?.queue.async { [weak self] in
          self?.fault = "Переполнение буфера. Проверьте аудиоустройство."
        }
      })
    streams[id] = src
  }
  func stalled(_ id: Int, since: Double) -> Bool {
    queue.sync { ProcessInfo.processInfo.systemUptime - max(since, channels[id]?.last ?? 0) > 5 }
  }
  func levels() -> ([Float], String?) {
    queue.sync {
      return ([0, 1].map { channels[$0]?.takeRMS() ?? 0 }, fault)
    }
  }
  private func advance(_ segments: AutoSegments, at now: Double) {
    if fault == nil {
      if let probe = segments.nextProbe(at: now) {
        let verifier = segments.verifier
        Task.detached(priority: .userInitiated) { [weak self] in
          let result: Result<Double?, Error>
          do { result = .success(try await verifier.check(probe)) } catch {
            result = .failure(error)
          }
          self?.queue.sync { [weak self] in
            guard let self, let segments = self.segments, segments.accepts(probe),
              self.fault == nil
            else { return }
            do { try segments.complete(probe, speechAt: result.get()) } catch {
              self.fault = "Ошибка проверки речи: " + error.localizedDescription
            }
          }
        }
      }
      do { try segments.advance(to: now) } catch { fault = error.localizedDescription }
    }
  }
  func automaticStatus(directory: URL) -> AutoStatus {
    let now = seconds
    return queue.sync {
      guard let segments else { return AutoStatus() }
      segments.directory = directory
      return segments.status(at: now)
    }
  }
  func startManualSegment() throws {
    let now = seconds
    try queue.sync { try segments?.startManual(at: now) }
  }
  func setSpeechTriggers(_ ids: Set<Int>) {
    let now = seconds
    queue.sync { segments?.setTriggers(ids, at: now) }
  }
  func setSpeechDetection(_ enabled: Bool) -> Bool {
    let now = seconds
    return queue.sync { segments?.setDetection(enabled, at: now) ?? false }
  }
  func endSegment() throws -> [AudioClip] {
    let now = seconds
    return try queue.sync {
      guard let segments else { return [] }
      try segments.finish(at: now)
      return segments.status(at: now).finished
    }
  }
  func close() throws {
    pause()
    if let segments {
      try queue.sync { try segments.finish(at: elapsed) }
      return
    }
    try queue.sync {
      for c in channels.values { try c.finish() }
      for file in meetingFiles.values { try file.finish() }
    }
    try String(Int(elapsed * 48000)).write(
      to: folder.appendingPathComponent("frames"), atomically: true, encoding: .utf8)
  }
}
