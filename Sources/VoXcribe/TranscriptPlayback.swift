import SwiftUI
import AVFoundation

// Keep frequent player ticks out of the transcript view hierarchy.
@MainActor final class TranscriptFocus: ObservableObject {
  @Published var hits = [TranscriptDocument.Hit]()
  @Published var following = true
  @Published var jump = 0
  var visible = Set<Int>()
  func suspend() { if following { following = false } }
  func follow() { following = true; jump += 1 }
}

@MainActor final class TranscriptPlayhead: ObservableObject {
  let focus = TranscriptFocus()
  @Published private(set) var seconds = 0.0
  @Published var drag: Double?
  @Published var speed: Float = 1
  private var target: URL?
  private var playingURL: URL?
  private var doc: TranscriptDocument?
  func bind(_ document: TranscriptDocument?, to url: URL?) {
    if target != url { focus.following = true; drag = nil; focus.visible = [] }
    target = url
    doc = document
    update()
  }
  func position(_ url: URL) -> Double { playingURL == url ? seconds : 0 }
  func move(to time: Double, url: URL?) {
    playingURL = url
    seconds = time
    update()
  }
  private func update() {
    let next = playingURL == target && target != nil ? doc?.active(at: seconds) ?? [] : []
    if next != focus.hits { focus.hits = next }
  }
}

struct TranscriptControls: View {
  @ObservedObject var files: Recordings
  @ObservedObject var clock: TranscriptPlayhead
  @ObservedObject var focus: TranscriptFocus
  let media: Media
  private var seconds: Double { min(media.duration, clock.drag ?? clock.position(media.url)) }
  private var playing: Bool { files.playing == media.url }
  private func stamp(_ value: Double) -> String {
    String(clockText(value).suffix(media.duration >= 3600 ? 8 : 5))
  }
  private func skip(_ delta: Double) {
    files.seek(media.url, to: max(0, min(media.duration, seconds + delta)))
  }
  private var transport: some View {
    HStack(spacing: 8) {
      Button { skip(-5) } label: { Image(systemName: "gobackward.5").frame(width: 24, height: 28) }
        .help("Назад на 5 секунд").accessibilityLabel("Назад на 5 секунд")
      Button { files.play(media.url) } label: {
        Image(systemName: playing ? "pause.fill" : "play.fill").foregroundStyle(.white)
          .frame(width: 32, height: 32).background(Color.accentColor, in: Circle())
      }.help(playing ? "Пауза" : "Слушать").accessibilityLabel(playing ? "Пауза" : "Слушать")
      Button { skip(5) } label: { Image(systemName: "goforward.5").frame(width: 24, height: 28) }
        .help("Вперёд на 5 секунд").accessibilityLabel("Вперёд на 5 секунд")
    }.font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
  }
  private var scrubber: some View {
    HStack(spacing: 8) {
      Text(stamp(seconds))
      Slider(value: Binding(get: { seconds }, set: { clock.drag = $0 }), in: 0...media.duration) { editing in
        if !editing, let value = clock.drag {
          files.seek(media.url, to: value)
          clock.drag = nil
        }
      }.frame(minWidth: 86).accessibilityLabel("Позиция воспроизведения")
      Text(stamp(media.duration)).foregroundStyle(.secondary)
    }.font(.callout.monospacedDigit()).lineLimit(1)
  }
  private var options: some View {
    HStack(spacing: 6) {
      Menu {
        ForEach([Float(0.5),0.75,1,1.25,1.5,1.75,2], id: \.self) { rate in
          Button {
            files.setSpeed(rate)
          } label: {
            if rate == clock.speed { Label(rate.formatted() + "×", systemImage: "checkmark") }
            else { Text(verbatim: rate.formatted() + "×") }
          }
        }
      } label: { Text(verbatim: clock.speed.formatted() + "×").monospacedDigit() }
        .menuStyle(.button).menuIndicator(.hidden).actionStyle().help("Скорость воспроизведения")
      Button {
        if focus.following { focus.suspend() } else { focus.follow() }
      } label: {
        Image(systemName: "scope")
      }.actionStyle(focus.following ? .accentColor : nil, icon: true)
        .help(focus.following ? "Отключить автопрокрутку" : "Следить за воспроизведением")
        .accessibilityLabel("Автопрокрутка").accessibilityValue(focus.following ? "Вкл." : "Выкл.")
    }
  }
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 14) { transport; scrubber; options }
      VStack(spacing: 6) {
        HStack { transport; Spacer(); options }
        scrubber
      }
    }.padding(.vertical, 11)
  }
}

struct FollowButton: View {
  @ObservedObject var focus: TranscriptFocus
  var body: some View {
    if !focus.following && !focus.hits.isEmpty {
      Button { focus.follow() } label: {
        Label("К текущей фразе", systemImage: "scope")
      }.actionStyle(.accentColor).padding(.bottom, 8)
    }
  }
}
