import SwiftUI

func voiceColor(track: Int?, name: String, media: Media) -> Color {
  let label = track.flatMap { media.tracks.indices.contains($0) ? media.label(for: media.tracks[$0]) : nil } ?? name
  if media.chatRole(for: track) != .other { return .blue }
  if label == "Система" { return .purple }
  if label == MeetingLabel.backup { return .brown }
  if label == MeetingLabel.mix || label == "Микс" { return .gray }
  let index = track ?? label.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
  return Color(hue: (0.47 + Double(max(0, index)) * 0.618034).truncatingRemainder(dividingBy: 1),
               saturation: 0.78, brightness: 0.82)
}

struct VoicePopover: View {
  let doc: TranscriptDocument
  let media: Media
  let files: Recordings
  let focus: TranscriptFocus
  let editing: Bool
  @ViewState private var open = false

  var body: some View {
    Button { open.toggle() } label: {
      Label("Дорожки и участники", systemImage: "sidebar.left")
    }.actionStyle().workspacePopover(isPresented: $open) {
      VoiceList(doc: doc, media: media, files: files, focus: focus, editing: editing, onJump: { open = false })
        .frame(width: 285, height: min(420, CGFloat(doc.voices.count) * 84 + 46)).padding(12)
    }
  }
}

struct VoiceList: View {
  let doc: TranscriptDocument
  let media: Media
  @ObservedObject var files: Recordings
  @ObservedObject var focus: TranscriptFocus
  var editing = false
  var onJump: (() -> Void)?

  private func microphoneChoice(for voice: TranscriptDocument.Voice) -> Binding<Bool>? {
    guard case .track(let track) = voice.id, media.chatRole(for: track) == .microphone else { return nil }
    return Binding(
      get: { files.isOwnReply(track: track, in: media) },
      set: { files.setPersonalMicrophone($0, track: track, in: media) })
  }

  var body: some View {
    let active = doc.voiceID(for: focus.chatRow)
    let selected = focus.selectedRow.flatMap { doc.rows.indices.contains($0) ? doc.rows[$0].turn : nil }
    let silent = doc.voices.filter { $0.turns.isEmpty }
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(doc.voices.filter { !$0.turns.isEmpty }) { voice in
            VoiceBadge(voice: voice, media: media, active: active == voice.id,
                       sounding: active == voice.id && focus.chatHit != nil,
                       microphoneIsMine: microphoneChoice(for: voice),
                       controls: VoiceArrows(voice: voice, clock: files.playhead, url: media.url,
                                             editing: editing, selected: selected) { turn in
                files.seek(media.url, to: turn.start)
                focus.follow(turn: turn)
                onJump?()
              })
          }
          if !silent.isEmpty {
            Text("Дорожки без реплик").font(.headline).foregroundStyle(.secondary)
              .padding(.top, silent.count == doc.voices.count ? 0 : 12)
              .accessibilityAddTraits(.isHeader)
            ForEach(silent) { voice in
              VoiceBadge(voice: voice, media: media, active: active == voice.id)
            }
          }
        }.padding(.trailing, 3)
      }
      .onChange(of: focus.selectedRow, initial: true) { _, row in
        if let id = doc.voiceID(for: row) { proxy.scrollTo(id) }
      }
    }
  }
}

struct VoiceBadge: View {
  let voice: TranscriptDocument.Voice
  let media: Media
  var active = false
  var sounding = false
  var microphoneIsMine: Binding<Bool>?
  var controls: VoiceArrows?
  @ViewState private var hovering = false
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  private var track: Int? {
    if case .track(let index) = voice.id { return index }
    return nil
  }
  private var summary: String {
    if voice.name == MeetingLabel.mix || voice.name == "Микс" { return "Общий звук" }
    if voice.name == MeetingLabel.backup { return "Резерв" }
    return "Реплик · \(voice.turns.count)" + (voice.seconds > 0 ? "  ·  " + durationText(voice.seconds) : "")
  }
  var body: some View {
    let color = voiceColor(track: track, name: voice.name, media: media)
    let navigable = controls != nil
    let showControls = navigable && (hovering || voiceOver)
    let shape = RoundedRectangle(cornerRadius: 12)
    HStack(spacing: 6) {
      if let track, media.tracks.indices.contains(track), media.tracks[track].label.hasPrefix(MeetingLabel.prefix) {
        Text(String(voice.name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased())
          .font(.caption.bold()).foregroundStyle(color).frame(width: 32, height: 32)
          .background(color.opacity(0.14), in: Circle())
      } else {
        Image(systemName: media.chatRole(for: track) == .microphone ? "mic" : "waveform").foregroundStyle(color).frame(width: 21)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 4) {
          Text(voice.name).font(.callout.weight(.semibold)).lineLimit(2).help(voice.name)
          if sounding { Image(systemName: "speaker.wave.2.fill").foregroundStyle(color) }
        }
        ZStack(alignment: .leading) {
          Text(summary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            .opacity(showControls ? 0 : 1)
          if showControls { controls }
        }.frame(minHeight: navigable ? 32 : nil, alignment: .leading)
        if let microphoneIsMine {
          Picker("Реплики микрофона", selection: microphoneIsMine) {
            Text("← Общие").tag(false)
            Text("Мои →").tag(true)
          }.labelsHidden().pickerStyle(.segmented)
            .help("Общий микрофон в помещении — реплики слева. Только ваш голос — справа. Выбор действует для всех версий этой записи.")
        }
      }
      Spacer(minLength: 0)
    }
    .padding(9).frame(minHeight: 56).background(color.opacity(active ? 0.19 : 0.10), in: shape)
      .overlay(shape.strokeBorder(color.opacity(active ? 0.65 : 0), lineWidth: 1).allowsHitTesting(false))
      .contentShape(shape)
      .onHover { hovering = $0 }
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}

struct VoiceArrows: View {
  let voice: TranscriptDocument.Voice
  @ObservedObject var clock: TranscriptPlayhead
  let url: URL
  let editing: Bool
  let selected: TranscriptDocument.Voice.Turn?
  let jump: (TranscriptDocument.Voice.Turn) -> Void

  var body: some View {
    let time = selected?.start ?? (clock.hasPosition(url) ? clock.position(url) : nil)
    let near = voice.neighbors(at: time)
    HStack(spacing: 10) {
      arrow("chevron.left", "Предыдущая реплика", near.previous)
      arrow("chevron.right", "Следующая реплика", near.next)
    }
  }

  private func arrow(_ symbol: String, _ title: String, _ turn: TranscriptDocument.Voice.Turn?) -> some View {
    Button { if let turn { jump(turn) } } label: {
      Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
        .frame(width: 32, height: 32).background(.background.opacity(0.75), in: Circle())
    }.buttonStyle(.plain).disabled(turn == nil || editing)
      .accessibilityLabel(title + " · " + voice.name)
      .help(title + (turn.map { " · " + clockText($0.start) } ?? ""))
  }
}
