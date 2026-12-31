import CoreFoundation
import Darwin
import Foundation

// Chrome owns this process. No network listener and no access to recordings.
let origin = "chrome-extension://mhimmafgmladelmookcmbnjcpcbeaehk/"
guard CommandLine.arguments.dropFirst().first == origin else { exit(2) }
let root = URL.applicationSupportDirectory.appending(path: "VoXcribe/Connect")
let app = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
let input = FileHandle.standardInput
let output = FileHandle.standardOutput
var remote: CFMessagePort?
var attemptedLaunch = false
func readExact(_ size: Int) throws -> Data? {
  var d = Data()
  while d.count < size {
    guard let more = try input.read(upToCount: size - d.count), !more.isEmpty else { return nil }
    d.append(more)
  }
  return d
}
func connect() -> CFMessagePort? {
  guard let name = try? String(contentsOf: root.appending(path: "endpoint"), encoding: .utf8),
    UUID(uuidString: name) != nil
  else { return nil }
  return CFMessagePortCreateRemote(nil, ("app.voxcribe." + name) as CFString)
}
func exchange(_ data: Data, type: String) -> Data? {
  if let p = remote, !CFMessagePortIsValid(p) { remote = nil }
  if remote == nil { remote = connect() }
  let auto: Bool
  if type == "room", let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
    let telemost = message["site"] as? String == "telemost.yandex.ru|telemost.yandex.ru"
    auto = FileManager.default.fileExists(atPath: root.appending(path: telemost ? "launch-telemost" : "launch").path)
  } else {
    auto = false
  }
  if remote == nil && (type == "show" || (auto && !attemptedLaunch)) {
    attemptedLaunch = true
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    task.arguments = ["-g", app.path]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    try? task.run()
    for _ in 0..<50 {
      usleep(100000)
      remote = connect()
      if remote != nil { break }
    }
  }
  guard let p = remote else { return nil }
  var result: Unmanaged<CFData>?
  let rc = CFMessagePortSendRequest(
    p, 1, data as CFData, 1, 3, CFRunLoopMode.defaultMode.rawValue, &result)
  guard rc == kCFMessagePortSuccess else {
    remote = nil
    return nil
  }
  return result?.takeRetainedValue() as Data?
}
struct Packet {
  let type: String
  let serial: Int
  let data: Data
}
func receive() throws -> Packet? {
  guard let header = try readExact(4) else { return nil }
  let n = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
  guard n > 0, n <= 131072, let data = try readExact(n),
    let msg = try JSONSerialization.jsonObject(with: data) as? [String: Any],
    let seq = msg["n"] as? Int, let type = msg["type"] as? String else { exit(3) }
  return Packet(type: type, serial: seq, data: data)
}
func send(_ reply: Data) throws {
  var length = UInt32(reply.count)
  try output.write(contentsOf: Data(bytes: &length, count: 4) + reply)
}

do {
  var deferred: Packet?
  var batches = false
  while let first = try deferred ?? receive() {
    deferred = nil
    var packets = [first]
    var size = first.data.count + 2
    // Only take ready packets. Never hold a packet waiting for another speaker.
    if batches && first.type == "pcm" {
      var fd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
      while packets.count < 16, poll(&fd, 1, 0) > 0, fd.revents & Int16(POLLIN) != 0,
        let next = try receive() {
        size += next.data.count + 1
        guard next.type == "pcm", size <= 131072 else { deferred = next; break }
        packets.append(next)
      }
    }
    var data = first.data
    if packets.count > 1 {
      data = Data([91])
      for (i, packet) in packets.enumerated() {
        if i > 0 { data.append(44) }
        data.append(packet.data)
      }
      data.append(93)
    }
    let answer = exchange(data, type: first.type)
    if first.type == "room" || answer == nil {
      let meta = answer.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:Any] }
      batches = meta?["batches"] as? Bool == true
    }
    if let answer, packets.count == 1 {
      try send(answer)
    } else {
      for packet in packets {
        var message: [String:Any] = ["n":packet.serial]
        if answer == nil {
          message["state"] = "offline"
          message["status"] = "VoXcribe не запущен. Нажмите «VoXcribe», чтобы открыть."
        }
        try send(JSONSerialization.data(withJSONObject: message))
      }
    }
  }
} catch { exit(4) }
