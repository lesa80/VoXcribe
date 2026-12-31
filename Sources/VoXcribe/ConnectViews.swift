import SwiftUI

struct SettingSwitch: View {
  let title: String
  @Binding var isOn: Bool
  var body: some View {
    HStack(spacing: 12) {
      Text(title).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
    }.frame(minHeight: 28)
  }
}

struct ConnectSettings: View {
  @ObservedObject var meeting: Conference
  let columns: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          Image(systemName: "video.fill").font(.title2).foregroundStyle(.white)
            .frame(width: 38, height: 38).background(
              .blue.gradient, in: RoundedRectangle(cornerRadius: 11))
          VStack(alignment: .leading, spacing: 3) {
            Text("Jitsi Meet").font(.title3.bold())
            Text("Показывать на главном экране").font(.body).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Toggle("Показывать Jitsi Meet", isOn: $meeting.options.available)
            .labelsHidden().disabled(meeting.recording)
        }
        if meeting.options.available {
          Divider()
          if meeting.editingSite || meeting.site.host.isEmpty {
            profileEditor.disabled(meeting.recording)
          } else {
            HStack(spacing: 12) {
              Image(systemName: "globe").font(.title3).foregroundStyle(.secondary).frame(width: 38)
              VStack(alignment: .leading, spacing: 3) {
                Text(meeting.site.name.isEmpty ? "Сайт встречи" : meeting.site.title)
                  .font(.headline).lineLimit(1).help(meeting.site.title)
                Text(meeting.site.host).font(.body).foregroundStyle(.secondary).textSelection(
                  .enabled)
                if !meeting.site.embeddedHost.isEmpty {
                  Text("Сервер Jitsi Meet · " + meeting.site.server).font(.callout).foregroundStyle(
                    .secondary
                  )
                  .textSelection(.enabled)
                }
              }
              Spacer(minLength: 0)
              Button("Изменить") { meeting.editSite(true) }.actionStyle().fixedSize()
                .help("Изменить название и адреса").accessibilityLabel("Изменить сайт")
                .disabled(meeting.recording)
            }
          }
        }
      }.padding(16).settingsPanel()

      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label(JitsiSite.telemost.title, systemImage: "video.circle.fill").font(.title3.bold())
          Spacer()
          if meeting.telemostAvailable {
            Toggle("Мониторинг", isOn: $meeting.followsTelemost).disabled(meeting.recording)
          } else {
            Button("Подключить…") { meeting.install(addTelemost: true) }
              .actionStyle(.accentColor).disabled(meeting.recording || meeting.editingSite)
          }
        }
        Text(meeting.telemostAvailable
          ? "После подключения нажмите ⟳ на карточке VoXcribe Connect в Chrome и обновите вкладку встречи."
          : "Добавит расширению Chrome доступ к telemost.yandex.ru.")
        Text("Голоса можно подписать в текущей записи. Сохраняются только полученные камеры и демонстрации. Для полной раскладки выберите «Вся вкладка конференции».")
        if !meeting.prepared && !meeting.message.isEmpty { Text(meeting.message).foregroundStyle(.orange) }
      }.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(16).settingsPanel()

      if meeting.prepared { extensionRow.padding(16).settingsPanel() }
      if meeting.anyAvailable {
        if meeting.recording {
          Label("Параметры записи можно изменить после завершения встречи.", systemImage: "lock")
            .foregroundStyle(.secondary)
        }
        if columns {
          HStack(alignment: .top, spacing: 14) {
            behavior
            audio
          }.fixedSize(horizontal: false, vertical: true)
        } else {
          behavior
          audio
        }
        videoSettings
        Label(
          "Предупредите участников о записи. У других участников индикатор записи VoXcribe не появится.",
          systemImage: "info.circle"
        ).font(.body).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(
          "VoXcribe Connect получает из Chrome отдельную аудиодорожку каждого участника встречи."
        )
        .foregroundStyle(.secondary)
      }
    }
  }

  private var profileEditor: some View {
    VStack(alignment: .leading, spacing: 10) {
      field("Название на панели и в именах файлов", "Jitsi Meet", $meeting.draft.name)
      field("Сайт встречи", "meet.jit.si", $meeting.draft.host)
      field(
        "Сервер Jitsi Meet (необязательно)", "Совпадает с сайтом встречи", $meeting.draft.embeddedHost)
      Text(
        "Укажите домен без https:// и пути к комнате. Заполните последнее поле, только если встреча открывается на другом сервере."
      )
      .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if !meeting.siteError.isEmpty { Text(meeting.siteError).foregroundStyle(.orange) }
      HStack {
        Spacer(minLength: 0)
        if meeting.prepared {
          Button("Отмена") { meeting.editSite(false) }.actionStyle()
        }
        Button(meeting.prepared ? "Применить" : "Установить расширение…") { meeting.install() }
          .actionStyle(.accentColor).disabled(meeting.draft.host.isEmpty)
      }.controlSize(.large)
    }
  }

  private func field(_ label: String, _ hint: String, _ value: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label).font(.callout.weight(.medium))
      TextField(hint, text: value).textFieldStyle(.roundedBorder).controlSize(.large)
        .accessibilityLabel(label)
    }
  }

  private var extensionRow: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "puzzlepiece.extension.fill").font(.title3)
          .foregroundStyle(.indigo).frame(width: 38).padding(.trailing, 4)
        VStack(alignment: .leading, spacing: 4) {
          Text("VoXcribe Connect").font(.headline)
          HStack(spacing: 6) {
            Circle().fill(
              meeting.reloadNeeded ? .orange : meeting.online ? Color.green : .secondary
            )
            .frame(width: 7, height: 7)
            Text(meeting.browserStatus).font(.body).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
        Button("Проверить") { meeting.check() }.actionStyle().fixedSize()
          .help("Проверить связь").accessibilityLabel("Проверить связь")
          .disabled(meeting.recording)
        Menu {
          Button("Обновить расширение…") { meeting.install(update: true) }
            .disabled(meeting.recording || meeting.editingSite)
          Button("Открыть расширения Chrome") { openChrome() }
          Button("Показать в Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([ConnectInstaller.folder])
          }
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.button).menuIndicator(.hidden).actionStyle(icon: true)
          .help("Управление расширением").accessibilityLabel("Управление расширением")
      }
      if !meeting.updateError.isEmpty {
        Label(meeting.updateError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !meeting.message.isEmpty {
        Text(meeting.message).font(.body).foregroundStyle(.secondary)
      }
      Button {
        withAnimation(.easeInOut(duration: 0.15)) { meeting.showHelp.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(.caption.bold())
            .rotationEffect(.degrees(meeting.showHelp ? 90 : 0)).accessibilityHidden(true)
          Text("Как подключить расширение").font(.body.weight(.medium))
        }.foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(meeting.showHelp ? "Развёрнуто" : "Свёрнуто")
      if meeting.showHelp {
        VStack(alignment: .leading, spacing: 9) {
          Text("Установленное расширение обновляется вместе с VoXcribe. При переходе с версии 1.5.0 или более ранней один раз нажмите ⟳ в Chrome после звонка.")
          Text("1. В Chrome откройте расширения и включите режим разработчика.")
          Text(
            "2. При первой установке выберите «Загрузить распакованное расширение». Нажмите ⇧⌘G и вставьте путь к папке. После смены адреса нажмите ⟳ на карточке VoXcribe Connect."
          )
          Text(ConnectInstaller.folder.path).font(.body.monospaced()).textSelection(.enabled)
            .foregroundStyle(.secondary)
          HStack {
            Button(meeting.copied ? "Скопировано" : "Копировать путь") {
              ConnectInstaller.copyPath()
              meeting.copied = true
            }.actionStyle()
            Button("Chrome") { openChrome() }.actionStyle()
          }
          Text(
            "3. Нажмите значок VoXcribe Connect. Обновите вкладку встречи перед следующим звонком.")
        }.font(.body).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
      }
    }
  }

  private func openChrome() {
    do { try ConnectInstaller.openChrome() } catch { meeting.message = error.localizedDescription }
  }

  private var videoSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Видеозапись", systemImage: "film").font(.headline)
      Divider()
      HStack {
        Text("Качество")
        Spacer()
        Picker("Качество", selection: $meeting.video.quality) {
          Text("Исходное").tag(0)
          Text("1080p").tag(1080)
          Text("720p").tag(720)
        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 256, alignment: .trailing)
      }
      HStack {
        Text("Частота кадров")
        Spacer()
        Picker("Частота кадров", selection: $meeting.video.fps) {
          ForEach([5, 15, 30], id: \.self) { Text("\($0) к/с").tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 256, alignment: .trailing)
      }
      Text("Выберите источники в меню «Видео» под названием сервиса. Каждый поток сохраняется отдельным MP4 рядом с аудиозаписью. Разрешение и частота ограничены исходным потоком.")
        .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if meeting.needsVideoUpdate {
        Label("Обновите VoXcribe Connect в настройках интеграции и перезагрузите расширение в Chrome.",
          systemImage: "arrow.clockwise").font(.body).foregroundStyle(.orange)
      }
    }.padding(16).settingsPanel().disabled(meeting.recording)
  }

  private var behavior: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Встреча", systemImage: "video").font(.headline)
      Divider()
      if !meeting.monitorsJitsi && !meeting.monitorsTelemost {
        Label("Включите нужный сервис в блоке «Мониторинг встреч».", systemImage: "video.slash.fill")
          .font(.body).foregroundStyle(.secondary)
      }
      SettingSwitch(title: "Открывать VoXcribe при входе во встречу", isOn: $meeting.options.launch)
        .disabled(!meeting.monitorsJitsi && !meeting.monitorsTelemost)
      SettingSwitch(title: "Показывать дорожки при подключении", isOn: $meeting.options.monitor)
        .disabled(!meeting.monitorsJitsi && !meeting.monitorsTelemost)
      HStack {
        Text("Ждать восстановления связи")
        Spacer(minLength: 0)
        Picker("Ожидание связи", selection: $meeting.options.grace) {
          ForEach([30, 60, 120, 300], id: \.self) { Text("\($0) с").tag($0) }
        }.labelsHidden().fixedSize()
      }.frame(minHeight: 28)
      Text(
        "В блоке «Источники» включите «Авто» рядом с нужным сервисом, чтобы записывать встречи при входе. Автозапись по речи на время встречи приостанавливается."
      )
      .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(16).frame(
      maxWidth: .infinity, maxHeight: columns ? .infinity : nil, alignment: .topLeading
    ).settingsPanel()
  }

  private var audio: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Аудиодорожки", systemImage: "waveform").font(.headline)
      Divider()
      Group {
        SettingSwitch(title: "Мой голос из встречи", isOn: $meeting.options.own)
        SettingSwitch(title: "Системный звук отдельно", isOn: $meeting.options.backup)
        SettingSwitch(title: "Общий микс голосов", isOn: $meeting.options.mix)
      }.disabled(meeting.recording)
      Text("Резервная дорожка включает весь звук Mac, в том числе другие приложения и уведомления.")
        .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(16).frame(
      maxWidth: .infinity, maxHeight: columns ? .infinity : nil, alignment: .topLeading
    ).settingsPanel()
  }
}

/// Both cards use the same provider list. A connection outage must not erase an automation.
struct MeetingMonitor: Identifiable {
  let id: String
  let title: String
  let enabled: Binding<Bool>
  let automatic: Binding<Bool>
  let online: Bool
  let canSetAuto: Bool
  let recording: Bool

  @MainActor static func configured(_ meeting: Conference) -> [Self] {
    var result = [Self]()
    if meeting.options.available {
      result.append(Self(id: "jitsi", title: meeting.site.title,
        enabled: Binding(get: { meeting.followsJitsi }, set: { meeting.followsJitsi = $0 }),
        automatic: Binding(get: { meeting.options.automatic }, set: { meeting.options.automatic = $0 }),
        online: meeting.online && !meeting.site.host.isEmpty,
        canSetAuto: !meeting.site.host.isEmpty || meeting.options.automatic, recording: meeting.recording))
    }
    if meeting.telemostAvailable {
      result.append(Self(id: "telemost", title: JitsiSite.telemost.title,
        enabled: Binding(get: { meeting.followsTelemost }, set: { meeting.followsTelemost = $0 }),
        automatic: Binding(get: { meeting.telemostAuto }, set: { meeting.telemostAuto = $0 }),
        online: meeting.online, canSetAuto: true, recording: meeting.recording))
    }
    return result
  }
}

private struct MeetingVideoMenu: View {
  @ObservedObject var meeting: Conference
  @ObservedObject var state: Session
  let telemost: Bool
  @Binding var sources: Set<VideoSource>
  @ViewState private var choosingVideo = false
  private var recording: Bool { meeting.recording && meeting.isTelemost == telemost }

  @ViewBuilder private func videoStatus(_ source: VideoSource) -> some View {
    let count = meeting.videoCounts[source] ?? 0
    if !sources.contains(source) {
      Text("Выключено").foregroundStyle(.secondary)
    } else if state.phase == .paused {
      Text("На паузе").foregroundStyle(.secondary)
    } else if !meeting.connected {
      Text("Ждём подключения").foregroundStyle(.secondary)
    } else if source == .tab && !meeting.tabProblem.isEmpty {
      Label("Захват не начался", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
    } else if meeting.videoErrors.contains(source) {
      Label("Ошибка записи видео", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
    } else if count > 0 {
      Label(count == 1 ? "Записывается" : "Записываются · \(count)", systemImage: "record.circle")
        .foregroundStyle(.green)
    } else {
      Text(source == .tab ? "Подключаем вкладку…" : "Ждём видеопоток").foregroundStyle(.secondary)
    }
  }

  var body: some View {
    let choices = sources
    let needsTab = recording && state.phase == .recording && choices.contains(.tab) && !meeting.tabLive
    return Button { choosingVideo.toggle() } label: {
      HStack(spacing: 5) {
        Image(systemName: choices.isEmpty ? "video" : "video.fill")
        Text(choices.isEmpty ? "Видео" : "Видео · \(choices.count)")
        Image(systemName: "chevron.down").font(.caption2.bold())
      }.font(.system(size: 12, weight: .medium)).fixedSize()
        .foregroundStyle(needsTab ? Color.orange : choices.isEmpty ? .secondary : .accentColor)
        .padding(.horizontal, 9).frame(height: 24)
        .background(.primary.opacity(0.06), in: Capsule())
    }.buttonStyle(.plain).help("Выбрать видеопотоки встречи")
      .workspacePopover(isPresented: $choosingVideo) {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Видеопотоки").font(.headline)
            Spacer()
            Text((meeting.video.quality == 0 ? "Исходное" : "\(meeting.video.quality)p") + " · \(meeting.video.fps) к/с")
              .font(.callout).foregroundStyle(.secondary)
          }
          Divider()
          ForEach(VideoSource.allCases.filter { !telemost || $0 != .speaker }, id: \.self) { source in
            HStack(spacing: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                if recording { videoStatus(source).font(.caption) }
              }
              Spacer(minLength: 0)
              Toggle(source.title, isOn: Binding(
                get: { sources.contains(source) },
                set: { enabled in
                  if enabled { sources.insert(source) }
                  else { sources.remove(source) }
                }
              )).labelsHidden().toggleStyle(RecorderSwitch(tint: .blue))
                .disabled(recording && meeting.needsVideoUpdate)
            }.frame(minHeight: 28)
          }
          Divider()
          if meeting.needsVideoUpdate {
            Text("Для переключения во время записи обновите VoXcribe Connect и перезагрузите вкладку встречи.")
          } else if choices.contains(.tab) {
            Text(meeting.tabLive ? "Вкладка записывается · \(meeting.tabSize)" :
              !meeting.tabProblem.isEmpty ? meeting.tabProblem :
              needsTab ? "Подключаем видео вкладки…" :
              "Захват вкладки можно включить и во время записи. Если Chrome запросит доступ, нажмите значок VoXcribe Connect на вкладке встречи.")
          } else {
            Text(recording ? "Звук продолжит записываться. При повторном включении начнётся новый видеофрагмент." :
              "Для каждого потока появится отдельный MP4 рядом с аудио. Предупредите участников о записи.")
          }
        }.font(.callout).frame(width: 298).fixedSize(horizontal: false, vertical: true).padding(16)
      }
  }

}

struct MeetingControls: View {
  @ObservedObject var meeting: Conference
  @ObservedObject var state: Session
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("Мониторинг встреч").font(.headline)
        Spacer()
        Button { meeting.settings() } label: { Image(systemName: "gearshape") }
          .buttonStyle(.plain).foregroundStyle(.secondary).help("Настройки интеграций")
      }.padding(.horizontal, 5)
      RecordingOptionsCard(compact: compact) {
        ForEach(MeetingMonitor.configured(meeting)) { monitor in
          Toggle(isOn: monitor.enabled) {
            Label(monitor.title, systemImage: monitor.enabled.wrappedValue ? "eye" : "eye.slash")
              .frame(maxWidth: .infinity, alignment: .leading)
          }.toggleStyle(RecorderSwitch(tint: .blue, showLabel: true)).disabled(monitor.recording)
            .accessibilityLabel("Учитывать встречи " + monitor.title)
            .help(monitor.recording ? "Сначала остановите запись встречи" :
              "При отключении вход в комнату не влияет на запись. Настройка автозаписи сохранится.")
          if monitor.enabled.wrappedValue {
            Divider()
            HStack(spacing: 6) {
              let telemost = monitor.id == "telemost"
              connection(monitor, active: telemost == meeting.isTelemost)
              if monitor.online || (monitor.recording && telemost == meeting.isTelemost) {
                MeetingVideoMenu(meeting: meeting, state: state, telemost: telemost,
                  sources: telemost ? $meeting.telemostSources : $meeting.video.sources)
                  .fixedSize().disabled(meeting.recording && telemost != meeting.isTelemost)
              } else {
                Button("Проверить") { meeting.settings() }.buttonStyle(.link).fixedSize()
              }
            }
          }
        }
      }
    }
  }

  private func connection(_ monitor: MeetingMonitor, active: Bool) -> some View {
    let status = meeting.connected && !active ? "Идёт другая встреча" :
      monitor.id == "jitsi" && meeting.site.host.isEmpty ? "Настроить сайт" : meeting.status
    return Button {
      if active && meeting.connected && state.meetingContext {
        meeting.showStreams()
        meeting.showMain?()
      }
      else { meeting.settings() }
    } label: {
      HStack(spacing: 9) {
        Image(systemName: "person.2.fill")
          .frame(width: 20)
          .foregroundStyle(active && meeting.connected ? Color.green : monitor.online ? .accentColor : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Group {
            if active && meeting.recording && !meeting.tabLive && !meeting.tabProblem.isEmpty {
              Label("Проверьте захват вкладки", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).help(meeting.tabProblem)
            } else {
              Text(status).foregroundStyle(.secondary)
            }
          }
          .font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }.buttonStyle(.plain).help(monitor.title + " · " + status)
  }
}

struct LiveTracksPane: View {
  @ObservedObject var meeting: Conference
  @ObservedObject var state: Session
  let back: Bool
  private var paused: Bool { state.phase == .paused }
  private var isMeeting: Bool { state.meetingContext }
  private var tint: Color { paused ? .orange : .red }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if back {
        Button {
          state.transcription.backToList()
        } label: {
          Label("Записи", systemImage: "chevron.left")
        }.actionStyle().controlSize(.large).padding(.top, 12).help("К записям (Esc)")
      }
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text(state.liveTitle).font(.title2.bold()).lineLimit(1).help(state.liveTitle)
          Text(isMeeting ? meeting.status : "Аудиодорожки").foregroundStyle(.secondary).lineLimit(2)
        }
        Spacer(minLength: 0)
        if state.hasActiveRecording {
          Label(clockText(state.elapsed), systemImage: paused ? "pause.fill" : "record.circle.fill")
            .foregroundStyle(tint).font(.headline.monospacedDigit()).fixedSize()
            .accessibilityLabel(state.status + " " + clockText(state.elapsed))
        }
        if isMeeting {
          Button {
            meeting.settings()
          } label: {
            Image(systemName: "gearshape")
          }.actionStyle(icon: true).help("Настройки встреч").accessibilityLabel("Настройки встреч")
        }
      }.frame(height: 80)
      Divider()
      if state.hasActiveRecording {
        GeometryReader { area in
          if area.size.width >= 690 {
            HSplitView {
              tracks.frame(minWidth: 260, idealWidth: 350)
              LiveChat(state: state, live: state.live).frame(minWidth: 315)
            }
          } else {
            VSplitView {
              tracks.frame(minHeight: 80, idealHeight: 160)
              LiveChat(state: state, live: state.live).frame(minHeight: 140)
            }
          }
        }
      } else {
        tracks
      }
      Divider()
      HStack {
        Label(
          state.hasActiveRecording ? state.liveStatus : "Запись не ведётся",
          systemImage: paused ? "pause.circle" : "waveform")
        Spacer()
        if isMeeting && meeting.recording {
          Text("48 кГц · моно  " + meeting.backend).lineLimit(1)
        }
      }.font(.callout).foregroundStyle(.secondary).frame(height: 48)
    }.padding(.horizontal, 20)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(nsColor: .textBackgroundColor))
  }

  private var tracks: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 18) {
        if isMeeting {
          if meeting.recording && !meeting.activeVideo.sources.isEmpty {
            Label("Видеопотоков в записи — \(meeting.videoCount)", systemImage: "video.fill").font(.headline)
            if meeting.needsVideoUpdate {
              Text("Для видеозаписи обновите VoXcribe Connect.").foregroundStyle(.orange)
            } else if meeting.activeVideo.sources.contains(.tab) && !paused {
              if meeting.tabLive {
                Label("Вкладка записывается · \(meeting.tabSize)", systemImage: "checkmark.circle.fill")
                  .foregroundStyle(.green)
              } else if meeting.tabProblem.isEmpty {
                Text("Подключаем видео вкладки…").foregroundStyle(.secondary)
              } else {
                Label(meeting.tabProblem, systemImage: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
              }
            }
          }
          meetingTracks
        } else {
          ForEach(0..<2, id: \.self) { i in
            if state.sources[i] {
              source(i).background(LiveTrackHighlight(live: state.live, track: i))
            }
          }
          if !state.sources.contains(true) {
            Label(
              "Включите источник звука, чтобы продолжить запись.", systemImage: "pause.circle"
            )
            .foregroundStyle(.secondary)
          }
        }
      }.padding(.vertical, 18).padding(.horizontal, 2)
    }
  }

  @ViewBuilder private var meetingTracks: some View {
    if meeting.lost {
      Text(
        meeting.backupLive
          ? "Дорожки встречи прерваны. Резерв продолжает записываться."
          : "Связь с расширением потеряна."
      ).foregroundStyle(.orange)
    }
    if !meeting.issue.isEmpty { Text(meeting.issue).foregroundStyle(.orange) }
    if !meeting.warning.isEmpty { Text(meeting.warning).foregroundStyle(.orange) }
    if !meeting.connected && !meeting.recording {
      ContentUnavailableView(
        "Ожидание встречи", systemImage: "person.2",
        description: Text("Откройте встречу в Chrome с расширением VoXcribe Connect."))
    } else {
      if meeting.isTelemost {
        Text("Чтобы подписать голос, раскройте дорожку. При смене говорящего проверьте имя.")
          .font(.callout).foregroundStyle(.secondary)
      }
      ForEach(Array(meeting.people.filter { !meeting.isTelemost || $0.local || $0.role == "voice" }.enumerated()), id: \.element.id) { index, p in
        if !p.local || meeting.options.own {
          participant(p, index: index)
            .background(LiveTrackHighlight(live: state.live, track: meeting.slots[p.id]))
        }
      }
      if meeting.backup { source(1) }
      if meeting.options.mix {
        Label("Микс голосов встречи будет создан при сохранении.", systemImage: "waveform")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private func source(_ index: Int) -> some View {
    let name = index == 0 ? "Микрофон" : "Системный звук"
    let color: Color = index == 0 ? .blue : .purple
    let device = state.routes[index].title
    return LiveTrackRow(
      name: name, subtitle: device, icon: index == 0 ? "mic.fill" : "speaker.wave.2.fill",
      color: color, bars: state.meters.waveforms[index].bars, stackedHeight: 64,
      waitingForSystemAudio: index == 1 && state.meters.waitingForSystemAudio
    ) {
      if isMeeting {
        Text(meeting.recording && !paused && !meeting.backupLive ? "Резерв недоступен" : "Резерв")
          .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
          .frame(width: 88, alignment: .trailing)
      }
    }
  }

  private func participant(_ p: BrowserPerson, index: Int) -> some View {
    let meter = meeting.meters[p.id] ?? MeetingMeter()
    let slot = meeting.slots[p.id].map { $0 - 2 } ?? index
    let color = [Color.blue, .purple, .teal, .orange, .indigo, .pink][slot % 6]
    let live =
      meeting.recording && state.phase == .recording && !meeting.lost && !p.muted && p.available
    let signal = live && meter.rms > 0.00001
    let status =
      paused
      ? "На паузе"
      : meeting.lost
        ? "Нет связи"
        : !p.available
          ? "Нет дорожки"
          : p.muted
            ? "Микрофон выключен"
            : !live
              ? "Ожидание" : signal ? "Есть звук" : meter.packets == 0 ? "Ожидание аудио" : "Тишина"
    return VStack(alignment: .leading) {
      Button {
        if meeting.expanded.contains(p.id) {
          meeting.expanded.remove(p.id)
        } else {
          meeting.expanded.insert(p.id)
        }
      } label: {
        LiveTrackRow(
          name: p.name, subtitle: status, icon: p.muted ? "mic.slash.fill" : "mic.fill",
          color: color, bars: meter.wave.bars
        ) {
          HStack(spacing: 8) {
            Text(signal ? "\(Int(20*log10(meter.rms))) дБFS" : "—")
              .monospacedDigit().frame(width: 66)
            Image(systemName: meeting.expanded.contains(p.id) ? "chevron.up" : "chevron.down")
              .frame(width: 14)
          }.font(.caption)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if meeting.expanded.contains(p.id) {
        if meeting.isTelemost && p.role == "voice" {
          VoiceNameEditor(meeting: meeting, person: p)
        }
        Text("ID \(p.id)  ·  пакетов \(meter.packets)  ·  пропущено \(meter.gaps) · опоздало \(meter.late) · \(meter.delayMS) мс · пакет до \(meeting.maxBatch) блоков").font(
          .caption.monospaced()
        ).foregroundStyle(.secondary).textSelection(.enabled)
      }
    }
  }
}

struct LiveTrackRow<Trailing: View>: View {
  let name: String
  let subtitle: String?
  let icon: String
  let color: Color
  let bars: [CGFloat]
  var stackedHeight: CGFloat = 46
  var waitingForSystemAudio = false
  @ViewBuilder var trailing: () -> Trailing

  private var identity: some View {
    HStack(spacing: 8) {
      Image(systemName: icon).foregroundStyle(color).frame(width: 32, height: 32)
        .background(color.opacity(0.12), in: Circle())
      VStack(alignment: .leading, spacing: 3) {
        Text(name).font(.headline).lineLimit(2).help(name)
        if let subtitle {
          Text(subtitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func wave(height: CGFloat) -> some View {
    SignalView(
      bars: bars, tint: color, name: name, height: height,
      waitingForSystemAudio: waitingForSystemAudio
    ).background(color.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        // Keep names aligned and leave at least two points per waveform sample.
        identity.frame(minWidth: 240, idealWidth: 240, maxWidth: 332, alignment: .leading)
          .layoutPriority(1)
        wave(height: 42).frame(minWidth: CGFloat(Waveform.width) * 2)
        trailing()
      }
      VStack(spacing: 6) {
        HStack {
          identity
          Spacer(minLength: 4)
          trailing()
        }
        wave(height: stackedHeight)
      }
    }
  }
}

private struct VoiceNameEditor: View {
  @ObservedObject var meeting: Conference
  let person: BrowserPerson
  @ViewState private var name = ""
  var body: some View {
    HStack {
      TextField("Имя участника", text: $name)
        .onAppear { name = person.name }
        .onSubmit { meeting.renameVoice(person.id, to: name) }
      Button("Применить") { meeting.renameVoice(person.id, to: name) }
      Button("Сбросить") {
        name = ""
        meeting.renameVoice(person.id, to: "")
      }
    }
  }
}
