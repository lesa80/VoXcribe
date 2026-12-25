import SwiftUI

func voiceColor(track: Int?, name: String, media: Media) -> Color {
  let label = track.flatMap { media.tracks.indices.contains($0) ? media.label(for: media.tracks[$0]) : nil } ?? name
  if label == "Микрофон" || (media.isMeeting && label == "Вы") { return .blue }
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
    }.actionStyle().popover(isPresented: $open) {
      VoiceList(voices: doc.voices, media: media, files: files, focus: focus, editing: editing, onJump: { open = false })
        .frame(width: 285, height: min(420, CGFloat(doc.voices.count) * 108 + 46)).padding(12)
    }
  }
}

struct VoiceList: View {
  let voices: [TranscriptDocument.Voice]
  let media: Media
  let files: Recordings
  var focus: TranscriptFocus?
  var editing = false
  var onJump: (() -> Void)?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        if focus != nil {
          let silent = voices.filter { $0.turns.isEmpty }
          ForEach(voices.filter { !$0.turns.isEmpty }) { voice in
            badge(voice)
          }
          if !silent.isEmpty {
            Text("Дорожки без реплик").font(.headline).foregroundStyle(.secondary)
              .padding(.top, silent.count == voices.count ? 0 : 12)
              .accessibilityAddTraits(.isHeader)
            ForEach(silent) { voice in badge(voice) }
          }
        } else {
          ForEach(voices) { voice in badge(voice) }
        }
      }.padding(.trailing, 3)
    }
  }

  private func badge(_ voice: TranscriptDocument.Voice) -> some View {
    VoiceBadge(voice: voice, media: media, clock: files.playhead, editing: editing, navigable: focus != nil && !voice.turns.isEmpty) { turn in
      files.seek(media.url, to: turn.start)
      focus?.follow(turn: turn)
      onJump?()
    }
  }
}

private struct VoiceBadge: View {
  let voice: TranscriptDocument.Voice
  let media: Media
  @ObservedObject var clock: TranscriptPlayhead
  let editing: Bool
  let navigable: Bool
  let jump: (TranscriptDocument.Voice.Turn) -> Void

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
    let time = clock.hasPosition(media.url) ? clock.position(media.url) : nil
    let near = voice.neighbors(at: time)
    let active = near.active != nil
    let shape = RoundedRectangle(cornerRadius: 12)
    HStack(spacing: 6) {
      if let track, media.tracks.indices.contains(track), media.tracks[track].label.hasPrefix(MeetingLabel.prefix) {
        Text(String(voice.name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased())
          .font(.caption.bold()).foregroundStyle(color).frame(width: 32, height: 32)
          .background(color.opacity(0.14), in: Circle())
      } else {
        Image(systemName: voice.name == "Микрофон" ? "mic" : "waveform").foregroundStyle(color).frame(width: 21)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(voice.name).font(.callout.weight(.semibold)).lineLimit(2).help(voice.name)
        Text(summary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        if navigable {
          HStack(spacing: 10) {
            arrow("chevron.left", "Предыдущая реплика", near.previous)
            arrow("chevron.right", "Следующая реплика", near.next)
            if active { Image(systemName: "speaker.wave.2.fill").foregroundStyle(color) }
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(9).frame(minHeight: 56).background(color.opacity(active ? 0.19 : 0.10), in: shape)
      .overlay(shape.strokeBorder(color.opacity(active ? 0.65 : 0), lineWidth: 1).allowsHitTesting(false))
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
