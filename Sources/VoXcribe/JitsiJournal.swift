import Foundation

/// Optional values are omitted when the Jitsi deployment does not expose them.
struct JitsiRoom: Codable, Equatable {
  var name: String?
  var subject: String?
  var displayName: String?
  var meetingId: String?
  var localId: String?
  var p2p: Bool?
  var e2ee: Bool?
  var breakout: Bool?
  var lobby: Bool?
  var locked: Bool?
}

/// One journal per recording. Keep changes, not the twice-per-second roster messages.
struct JitsiJournal: Encodable {
  struct State: Encodable, Equatable {
    let room: JitsiRoom
    let backend: String
    let issue: String
    let warning: String
    let backupLive: Bool
  }
  struct Event: Encodable {
    let event: String
    let at: Date
    let audioSeconds: Double
    let state: State?
    let participants: [BrowserPerson]
    let departed: [String]
  }

  var schemaVersion = 1
  let sessionID: String
  let site: String
  let host: String
  let server: String
  let extensionVersion: String
  let observedAt: Date
  let startedAt: Date
  let options: ConnectOptions
  var endedAt: Date?
  var duration: Double?
  var participantTracks = [String: String]()
  var video: VideoOptions?
  var videoClips: [VideoClip]?
  var events = [Event]()
  private var previous: State?
  private var roster = [String: BrowserPerson]()

  enum CodingKeys: CodingKey {
    case schemaVersion, sessionID, site, host, server, extensionVersion, observedAt, startedAt
    case options, video, videoClips, endedAt, duration, participantTracks, events
  }

  init(sessionID: String, site: String, host: String, server: String, extensionVersion: String,
    observedAt: Date, startedAt: Date, options: ConnectOptions) {
    self.sessionID = sessionID
    self.site = site
    self.host = host
    self.server = server
    self.extensionVersion = extensionVersion
    self.observedAt = observedAt
    self.startedAt = startedAt
    self.options = options
  }

  mutating func capture(_ event: String, time: Double, room: JitsiRoom, people: [BrowserPerson],
    backend: String, issue: String, warning: String, backupLive: Bool) {
    let state = State(room: room, backend: backend, issue: issue, warning: warning, backupLive: backupLive)
    let next = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard event != "update" || previous != state || next != roster else { return }
    let changed = next.values.filter { roster[$0.id] != $0 }.sorted { $0.id < $1.id }
    let left = roster.keys.filter { next[$0] == nil }.sorted()
    events.append(Event(event: event, at: Date(), audioSeconds: time,
      state: previous == state ? nil : state, participants: changed, departed: left))
    previous = state
    roster = next
  }

  func write(to folder: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(self).write(to: folder.appendingPathComponent(Export.journalFile), options: .atomic)
  }
}
