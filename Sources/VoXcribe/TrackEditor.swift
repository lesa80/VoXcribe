import SwiftUI

private func editTime(_ frame: Int) -> String {
  let time = Double(frame) / 48000
  return (time >= 3600 ? clockText(time) : String(clockText(time).suffix(5)))
    + String(format: ".%02d", frame % 48000 / 480)
}

struct TrackEditor: View {
  @ObservedObject var editor: EditSession
  @ObservedObject var files: Recordings
  let width: CGFloat
  let height: CGFloat
  private var tight: Bool { width < 550 }
  private var short: Bool { height < 490 }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let message = editor.problem {
        Text(message).foregroundStyle(.red).lineLimit(1).help(message).padding(.vertical, 4)
      }
      if let audio = editor.audio {
        VStack(spacing: short ? 7 : 12) {
          if width >= 980 {
            HStack(spacing: 16) {
              transport
              Divider().frame(height: 24)
              exportTools.fixedSize(horizontal: true, vertical: false)
            }
          } else {
            transport
            exportTools
          }
          if width < 410 {
            editTools.labelStyle(.titleOnly)
          } else {
            editTools
          }
          if editor.zoom > 1 {
            Slider(
              value: Binding(get: { Double(editor.offset) }, set: { editor.offset = Int($0) }),
              in: 0...Double(max(1, editor.maxOffset))
            )
            .accessibilityLabel("Видимая часть записи")
          }
          ruler
          lanes(audio.channels)
        }.padding(.horizontal, 2).padding(.vertical, short ? 8 : 16)
      } else if editor.problem == nil {
        ProcessingProgress(title: "Читаем дорожки…", time: editor.processing).frame(
          maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Spacer()
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .disabled(editor.saving)
    .task(id: editor.id) { if editor.audio == nil { await editor.load() } }
    .onDisappear { editor.stop() }
    .sheet(item: $editor.splitPlan) { plan in
      SplitDialog(plan: plan, editor: editor, files: files)
    }
  }

  private func lanes(_ channels: [EditAudio.Channel]) -> some View {
    GeometryReader { bounds in
      let spacing: CGFloat = short ? 6 : 10
      let count = CGFloat(max(1, channels.count))
      let share = (bounds.size.height - (count - 1) * spacing) / count
      let laneHeight = max(short ? 78 : 96, min(share, 180))
      ScrollView {
        LazyVStack(spacing: spacing) {
          ForEach(channels) { channel in
            TrackLane(editor: editor, channel: channel, short: short)
              .frame(height: laneHeight)
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private var exportTools: some View {
    HStack(spacing: 10) {
      if let audio = editor.audio, audio.channels.count > 1 || audio.meetingMix != nil {
        Menu {
          Text("Включить в копию и обе части")
          ForEach(audio.channels) { ch in
            Toggle(
              audio.media.label(for: ch.track),
              isOn: Binding(
                get: { !editor.omitted.contains(ch.id) },
                set: { on in
                  editor.stop()
                  if on {
                    editor.omitted.remove(ch.id)
                  } else if audio.channels.count - editor.omitted.count > 1 {
                    editor.omitted.insert(ch.id)
                  }
                }))
          }
          if let mix = editor.includeMix {
            Divider()
            Toggle("Микс встречи", isOn: Binding(get: { mix }, set: { editor.includeMix = $0 }))
          }
        } label: {
          if tight { Image(systemName: "checklist") }
          else { Label("Дорожки", systemImage: "checklist") }
        }.menuStyle(.button).menuIndicator(.hidden).actionStyle(icon: tight)
          .fixedSize().help("Выбрать дорожки для сохранения").accessibilityLabel("Дорожки для сохранения")
      }
      if editor.saving {
        ProgressView().controlSize(.small)
        ElapsedTime(time: editor.processing)
      } else if width > 650 {
        Label("Копия в M4A", systemImage: "waveform").foregroundStyle(.secondary)
          .help("Рядом с оригиналом")
      }
      Spacer(minLength: 0)
      Button {
        editor.requestSplit()
      } label: {
        Label("Разделить", systemImage: "rectangle.split.2x1")
      }.actionStyle().disabled(!editor.canSplit).help("Разделить по курсору на два файла")
      Button("Сохранить копию") { Task { await editor.save(files: files) } }
        .actionStyle(.blue)
    }.controlSize(tight ? .regular : .large)
  }

  private var ruler: some View {
    let first = editor.offset
    let visible = editor.visibleCount
    return Canvas { context, size in
      for i in 0...24 {
        let x = size.width * CGFloat(i) / 24
        let major = i % 6 == 0
        let tick = CGRect(x: x, y: major ? 14 : 17, width: 1, height: major ? 7 : 4)
        context.fill(Path(tick), with: .color(.secondary.opacity(0.5)))
        if major {
          let frame = first + visible * i / 24
          let label = Text(editTime(frame)).font(.caption.monospacedDigit()).foregroundStyle(
            .secondary)
          context.draw(
            label, at: CGPoint(x: x, y: 0),
            anchor: i == 0 ? .topLeading : (i == 24 ? .topTrailing : .top))
        }
      }
    }.padding(.horizontal, 14).frame(height: 21)
  }

  private var transport: some View {
    HStack(spacing: tight ? 7 : 12) {
      Button {
        files.stopPlayback()
        editor.play()
      } label: {
        Image(systemName: editor.playing ? "pause.fill" : "play.fill").frame(width: 20, height: 24)
      }.actionStyle(.accentColor, icon: true).controlSize(.large)
        .keyboardShortcut(.space, modifiers: []).accessibilityLabel(
          editor.playing ? "Пауза" : "Слушать")
      Text(editTime(editor.cursor)).font(
        .system(size: tight ? 17 : 22, weight: .medium, design: .rounded)
      )
      .monospacedDigit()
      if !tight {
        Text("/ " + editTime(editor.timeline.count)).foregroundStyle(.secondary).monospacedDigit()
      }
      Spacer()
      Button {
        editor.undo()
      } label: {
        Image(systemName: "arrow.uturn.backward")
      }
      .actionStyle(icon: true).disabled(editor.history.isEmpty).accessibilityLabel("Отменить правку").help("Отменить правку").keyboardShortcut(
        "z", modifiers: .command)
      Button {
        editor.magnify(editor.zoom / 2)
      } label: {
        Image(systemName: "minus.magnifyingglass")
      }
      .actionStyle(icon: true).disabled(editor.zoom == 1).help("Уменьшить масштаб").accessibilityLabel("Уменьшить масштаб")
      Text("×\(editor.zoom)").monospacedDigit().frame(minWidth: 28)
      Button {
        editor.magnify(editor.zoom * 2)
      } label: {
        Image(systemName: "plus.magnifyingglass")
      }
      .actionStyle(icon: true).help("Увеличить масштаб").disabled(editor.visibleCount < 48000 || editor.zoom >= 4096)
      .accessibilityLabel("Увеличить масштаб")
    }
  }

  private var editTools: some View {
    HStack(spacing: 10) {
      if let selected = editor.selection {
        Text(
          tight
            ? editTime(selected.count)
            : editTime(selected.lowerBound) + " – " + editTime(selected.upperBound)
        )
        .monospacedDigit()
        Button {
          editor.selection = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help("Снять выделение")
      } else {
        Text(tight ? "Выделите звук" : "Протяните по волне, чтобы выделить фрагмент").foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer()
      Button {
        guard let selected = editor.selection else { return }
        editor.change { $0.edit(selected, mute: editor.active) }
      } label: {
        Label("Заглушить", systemImage: "speaker.slash")
      }.actionStyle().disabled(editor.selection == nil)
        .fixedSize().help("Заглушить выделенный участок активной дорожки")
      Button {
        guard let selected = editor.selection else { return }
        editor.change { $0.edit(selected) }
        editor.cursor = selected.lowerBound
        editor.selection = nil
      } label: {
        Label("Вырезать", systemImage: "scissors")
      }.actionStyle().disabled(!editor.canCut)
        .fixedSize().help("Вырезать интервал на всех дорожках, сохранив синхронизацию")
    }.controlSize(tight ? .regular : .large)
  }
}

private struct TrackLane: View {
  @ObservedObject var editor: EditSession
  let channel: EditAudio.Channel
  let short: Bool
  var tint: Color { [Color.blue, .purple, .teal, .orange, .indigo, .pink][channel.id % 6] }
  var body: some View {
    VStack(spacing: 6) {
      HStack {
        Label(
          editor.audio?.media.label(for: channel.track) ?? MeetingLabel.display(channel.title),
          systemImage: channel.title == "Микрофон"
            ? "mic.fill" : (channel.title == "Система" ? "speaker.wave.2.fill" : "waveform")
        )
        .font(.headline).foregroundStyle(tint).lineLimit(1)
        Spacer()
        if (editor.audio?.channels.count ?? 0) >= 2 {
          Button {
            editor.stop()
            if let selected = editor.selection { editor.cursor = selected.lowerBound }
            editor.solo = editor.solo == channel.id ? nil : channel.id
          } label: {
            Label(
              editor.solo == channel.id ? "Слушать вместе" : "Слушать отдельно",
              systemImage: "headphones")
          }.actionStyle(editor.solo == channel.id ? tint : nil)
            .controlSize(.regular)
        }
      }
      GeometryReader { g in
        wave.opacity(editor.solo == nil || editor.solo == channel.id ? 1 : 0.4)
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0).onChanged { gesture in
              @MainActor func frame(_ x: CGFloat) -> Int {
                editor.offset
                  + Int(min(1, max(0, x / max(1, g.size.width))) * CGFloat(editor.visibleCount))
              }
              let first = frame(gesture.startLocation.x)
              let end = abs(gesture.translation.width) < 2 ? first : frame(gesture.location.x)
              editor.select(first, end, channel: channel.id)
            })
      }.frame(minHeight: 12)
    }.padding(.horizontal, 14).padding(.vertical, short ? 6 : 10)
      .background(
        tint.opacity(editor.active == channel.id ? 0.09 : 0.035),
        in: RoundedRectangle(cornerRadius: 16)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 16).strokeBorder(
          tint.opacity(editor.active == channel.id ? 0.5 : 0.13)))
  }

  private var wave: some View {
    let offset = editor.offset
    let count = editor.visibleCount
    let cursor = editor.cursor
    let selected = editor.selection
    let levels = editor.levels[channel.id] ?? []
    let color = tint
    return Canvas { context, size in
      let width = size.width
      let h = size.height
      func x(_ frame: Int) -> CGFloat { CGFloat(frame - offset) / CGFloat(count) * width }
      func shade(_ interval: Range<Int>, _ fill: Color) {
        let left = max(0, x(interval.lowerBound))
        let right = min(width, x(interval.upperBound))
        if left < right {
          context.fill(
            Path(CGRect(x: left, y: 0, width: right - left, height: h)), with: .color(fill))
        }
      }
      if let selected { shade(selected, .blue.opacity(0.18)) }
      let bars = max(1, Int(width / 3))
      var path = Path()
      for i in 0..<bars {
        let first = min(levels.count, (offset + i * count / bars) / EditAudio.strideSize)
        let end = min(
          levels.count, max(first + 1, (offset + (i + 1) * count / bars) / EditAudio.strideSize))
        let peak = levels[first..<end].max() ?? 0
        let length = max(1, min(h, CGFloat(sqrt(peak * 2.9)) * h))
        path.addRoundedRect(
          in: CGRect(
            x: CGFloat(i) * width / CGFloat(bars), y: (h - length) / 2, width: 2, height: length),
          cornerSize: CGSize(width: 1, height: 1))
      }
      context.fill(path, with: .color(color))
      if cursor >= offset && cursor <= offset + count {
        context.fill(
          Path(CGRect(x: min(width - 2, x(cursor)), y: 0, width: 2, height: h)),
          with: .color(.primary))
      }
    }
  }
}

private struct SplitDialog: View {
  let plan: SplitPlan
  @ObservedObject var editor: EditSession
  let files: Recordings

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Разделить запись на два файла?", systemImage: "rectangle.split.2x1")
        .font(.title2.bold())
      Text(
        "Точка разделения — \(editTime(plan.cursor)). В новые файлы войдут выбранные дорожки с правками. Оригинал останется без изменений."
      )
      .fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 12) {
        ForEach(plan.parts, id: \.url) { part in
          if part.range.lowerBound > 0 { Divider() }
          HStack(spacing: 12) {
            Image(systemName: "waveform").foregroundStyle(.blue).font(.title2)
            VStack(alignment: .leading, spacing: 4) {
              Text(part.url.lastPathComponent).font(.headline).lineLimit(2).truncationMode(.middle)
                .help(part.url.lastPathComponent)
              Text(editTime(part.range.lowerBound) + " – " + editTime(part.range.upperBound))
                .foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Text(editTime(part.range.count)).monospacedDigit().fontWeight(.medium).help(
              "Длительность")
          }
        }
      }.padding(16).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
      Text("Обе части сохранятся рядом с оригиналом и появятся в списке записей.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Отмена") { editor.splitPlan = nil }.actionStyle().keyboardShortcut(.cancelAction)
        Button("Разделить") { Task { await editor.save(files: files, split: plan) } }
          .actionStyle(.blue).keyboardShortcut(.defaultAction)
      }.controlSize(.large)
    }.padding(24).workspaceDialog(minimumWidth: 490, fitContent: true)
  }
}
