import SwiftUI

struct LivePreferences: View {
  @AppStorage("liveMeeting") private var meeting = true
  @AppStorage("liveManual") private var manual = true
  @AppStorage("liveAuto") private var automatic = false
  @AppStorage("livePartial") private var partial = true
  @AppStorage("liveOpen") private var open = false
  @ObservedObject var job: Transcription
  @AppStorage("tinyEconomy") private var economy = false
  @AppStorage("liveModel") private var model = SpeechModel.giga.rawValue

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Онлайн-транскрибация", systemImage: "captions.bubble").font(.headline)
      Text("Речь распознаётся на этом Mac. Чат и субтитры доступны в виджете записи.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      SettingSwitch(title: "Встречи в Chrome", isOn: $meeting)
      SettingSwitch(title: "Ручная запись, включая запись экрана", isOn: $manual)
      SettingSwitch(title: "Автозапись по речи", isOn: $automatic)
      Picker("Движок для новых записей", selection: $model) {
        ForEach(SpeechModel.recognizers) { engine in
          let ready = job.models.contains { $0.id == engine && $0.installed }
          Text(engine.title + (ready ? "" : " · требуется установка")).tag(engine.rawValue).disabled(!ready)
        }
      }
      if model == SpeechModel.tiny.rawValue {
        SettingSwitch(title: "Экономичный режим TinyASR", isOn: $economy)
      }
      if !job.models.contains(where: { $0.id.rawValue == model && $0.installed }) {
        Label("Скачайте выбранный движок ниже или выберите установленный.", systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      }
      SettingSwitch(title: "Показывать незавершённые реплики", isOn: $partial)
      SettingSwitch(title: "Открывать чат в виджете при старте", isOn: $open)
    }
  }
}

struct LiveWidgetButton: View {
  @ObservedObject var state: Session
  var body: some View {
    let open = state.liveWidget != .closed
    let title = open ? "Свернуть транскрипцию" : "Чат и субтитры"
    Button {
      state.liveWidget = open ? .closed : .chat
    } label: {
      Image(systemName: open ? "chevron.up" : "bubble.left.and.bubble.right")
    }.actionStyle(icon: true).help(title).accessibilityLabel(title)
    .contextMenu {
      Button("Чат") { state.liveWidget = .chat }
      Button("Субтитры") { state.liveWidget = .captions }
    }
  }
}

private struct FollowScroll: NSViewRepresentable {
  @Binding var following: Bool
  final class Observer: NSView {
    var update: ((Bool) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      guard window != nil, let scroll = enclosingScrollView else { return }
      for name in [NSScrollView.didLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)), name: name, object: scroll)
      }
    }
    @objc private func moved(_ note: Notification) {
      guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
      let visible = scroll.documentVisibleRect
      update?(document.isFlipped ? document.bounds.maxY - visible.maxY < 16 : visible.minY < 16)
    }
  }
  func makeNSView(context: Context) -> Observer { Observer() }
  func updateNSView(_ view: Observer, context: Context) { view.update = { following = $0 } }
}

struct LiveTrackHighlight: View {
  @ObservedObject var live: LiveTranscript
  let track: Int?
  var body: some View {
    if let track, live.highlighted?.track == track {
      RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.12))
    }
  }
}

struct LiveChat: View {
  @ObservedObject var state: Session
  @ObservedObject var live: LiveTranscript
  var widget = false
  @AppStorage("liveNames") private var names = true
  @AppStorage("liveTimes") private var times = true
  @AppStorage("liveFont") private var font = 15
  @AppStorage("captionFont") private var captionFont = 21
  @ViewState private var following = true
  @ViewState private var unread = 0
  private var captions: Bool { widget && state.liveWidget == .captions }
  private var status: String {
    if let issue = live.issue { return issue }
    if !live.running { return "Распознавание выключено" }
    if state.phase == .paused { return "Запись на паузе" }
    if live.delayed { return "Распознавание отстаёт" }
    return live.lines.isEmpty ? "Ожидание речи…" : live.model.title
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if widget {
          Picker("Режим", selection: $state.liveWidget) {
            Text("Чат").tag(LiveWidgetMode.chat)
            Text("Субтитры").tag(LiveWidgetMode.captions)
          }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 182)
        } else {
          Label("Транскрипция", systemImage: "bubble.left.and.bubble.right").font(.headline)
        }
        Spacer(minLength: 0)
        Toggle("Распознавание", isOn: Binding(get: { live.running }, set: { live.enable($0) }))
          .toggleStyle(RecorderSwitch(tint: .accentColor)).labelsHidden().help("Распознавать речь во время записи")
        options
      }.padding(.horizontal, 14).frame(height: 42)
      Divider()
      if live.lines.isEmpty {
        Text(status).foregroundStyle(.secondary).multilineTextAlignment(.center)
          .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        if !live.running || live.delayed || state.phase == .paused {
          Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2).padding(.top, 4)
        }
        if captions, let line = live.lines.max(by: { $0.end < $1.end }) {
          VStack(alignment: .leading, spacing: 5) {
            author(line)
            Text(line.text).font(.system(size: CGFloat(captionFont), weight: .medium))
              .lineLimit(3).truncationMode(.head).textSelection(.enabled)
          }.padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contextMenu { Button("Скопировать") { copy(line.text) } }
        } else {
          chat
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var options: some View {
    Menu {
      if widget {
        Button("Открыть текущую запись") {
          state.revealLive()
        }
        Menu("Прозрачность виджета") { WidgetTransparency() }
      } else {
        Button("Показать чат в виджете") {
          state.recorderWidgetEnabled = true
          state.liveWidget = .chat
        }
      }
      Toggle("Имена", isOn: $names)
      Toggle("Время", isOn: $times)
      if !live.meeting { Toggle("Микрофон — мои реплики", isOn: $live.personalMic) }
      Picker("Размер текста", selection: captions ? $captionFont : $font) {
        ForEach([13, 15, 17, 19, 21, 24, 28], id: \.self) { size in Text("\(size) пт").tag(size) }
      }
      Divider()
      Button("Скопировать весь текст") {
        copy(live.lines.map { $0.text }.joined(separator: "\n"))
      }.disabled(live.lines.isEmpty)
    } label: {
      Image(systemName: "ellipsis.circle").font(.title3)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Вид и действия")
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  private func mine(_ line: LiveLine) -> Bool { line.mine || (line.track == 0 && live.personalMic) }
  private func tint(_ line: LiveLine) -> Color {
    if line.track == 0 { return .blue }
    if line.track == 1 { return .purple }
    return [Color.blue, .purple, .teal, .orange, .indigo, .pink][(line.track - 2) % 6]
  }
  private func author(_ line: LiveLine) -> some View {
    HStack(spacing: 6) {
      if names {
        Text(mine(line) ? "Вы" : MeetingLabel.display(line.name))
          .font(.callout.weight(.semibold)).foregroundStyle(tint(line)).lineLimit(1)
      }
      if times { Text(clockText(line.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
      if line.draft { Image(systemName: "ellipsis").foregroundStyle(.secondary).help("Речь ещё уточняется") }
    }
  }
  private func row(_ line: LiveLine) -> some View {
    let own = mine(line)
    return VStack(alignment: own ? .trailing : .leading, spacing: 4) {
      author(line)
      Text(line.text).font(.system(size: CGFloat(font))).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8).padding(.horizontal, 11)
        .background(tint(line).opacity(line.draft ? 0.07 : 0.13), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
          if live.highlighted?.id == line.id {
            RoundedRectangle(cornerRadius: 12).stroke(tint(line), lineWidth: 1)
          }
        }
    }.contentShape(Rectangle())
      .onTapGesture { live.highlighted = live.highlighted?.id == line.id ? nil : line }
      .contextMenu { Button("Скопировать реплику") { copy(line.text) } }
      .padding(own ? .leading : .trailing, widget ? 22 : 50)
      .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
  }

  private var chat: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          ForEach(live.lines) { line in row(line) }
          Color.clear.frame(height: 1).id("tail")
        }.padding(12).background(FollowScroll(following: $following))
      }
      .onAppear { if following { proxy.scrollTo("tail", anchor: .bottom) } }
      .onChange(of: live.lines.last) { previous, next in
        if following { proxy.scrollTo("tail", anchor: .bottom) }
        else if previous?.id != next?.id { unread += 1 }
      }
      .onChange(of: following) { _, value in if value { unread = 0 } }
      .overlay(alignment: .bottom) {
        if !following {
          Button {
            following = true
            proxy.scrollTo("tail", anchor: .bottom)
          } label: {
            Label(unread > 0 ? "Новые реплики · \(unread)" : "К последней реплике", systemImage: "arrow.down")
          }.actionStyle(.accentColor).padding(.bottom, 10)
        }
      }
    }
  }
}
