import AppKit
import SwiftUI

struct SettingsView: View {
  @ObservedObject var meeting: Conference
  @ObservedObject var folder: RecordingFolder
  @ObservedObject var filter: AppFilter
  @ObservedObject var transcription: Transcription
  @AppStorage("stopAfter") private var stopAfter = 30
  @AppStorage("settingsPage") private var page = 0
  static let updatesPage = 7
  let session: Session
  let edits: LanguageEdits
  let recordingStatus: String?
  let close: () -> Void

  private func report(_ error: Error) {
    let alert = NSAlert(error: error)
    alert.window.level = .modalPanel
    alert.runModal()
  }

  private func choose() {
    let panel = NSOpenPanel()
    panel.title = "Папка для записей VoXcribe"
    panel.prompt = "Выбрать"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL =
      FileManager.default.fileExists(atPath: folder.url.path) ? folder.url : .musicDirectory
    panel.level = .modalPanel
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try folder.select(url) } catch { report(error) }
  }

  private func reveal() {
    do {
      try RecordingFolder.prepare(folder.url)
      if !NSWorkspace.shared.open(folder.url) {
        throw Failure("Не удалось открыть папку в Finder.")
      }
    } catch { report(error) }
  }

  private struct Section {
    let title: String
    let symbol: String
    let color: Color
    let hint: String
    init(_ title: String, _ symbol: String, _ color: Color, _ hint: String) {
      self.title = title
      self.symbol = symbol
      self.color = color
      self.hint = hint
    }
  }

  // Keep existing settings page indices stable for saved preferences and shortcuts.
  private let sections = [
    Section("Запись", "mic.fill", .blue, "Где сохранять новые записи и какие дорожки будут в файле."),
    Section("Автозапись", "waveform", .purple, "Запись по голосу включается на главном экране в блоке «Автозапись»."),
    Section("Расшифровка", "text.alignleft", .teal, "Распознавание речи выполняется на этом Mac."),
    Section("Интеграции", "puzzlepiece.extension.fill", .indigo, "Подключите сервис встреч, чтобы записывать голоса участников по отдельности."),
    Section("Подключения", "network", .blue, "Укажите адрес сервера и выберите модель для обработки текста."),
    Section("Промпты", "text.bubble.fill", .purple, "Инструкции для исправления расшифровки и создания документов."),
    Section("Словари", "character.book.closed.fill", .orange, "Подскажите модели правильное написание имён, сокращений и терминов."),
    Section("Обновления", "arrow.down.circle.fill", .blue, "Новые версии VoXcribe и загрузка с GitHub.")
  ]
  private var current: Int { sections.indices.contains(page) ? page : 0 }

  private let generalPages = [0, 1, 2, 3, Self.updatesPage]
  private let modelPages = [4, 5, 6]

  private func links(_ range: [Int]) -> some View {
    ForEach(range, id: \.self) { index in
      let entry = sections[index]
      Button { page = index } label: {
        HStack(spacing: 11) {
          Image(systemName: entry.symbol).font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white).frame(width: 29, height: 29)
            .background(entry.color.gradient, in: RoundedRectangle(cornerRadius: 8))
          Text(entry.title).font(.system(size: 14, weight: current == index ? .semibold : .regular))
          Spacer(minLength: 0)
          if modelPages.contains(index) { PendingChange(edits: edits, tab: index - 4) }
        }.padding(.horizontal, 10).frame(height: 44)
          .background(current == index ? Color.accentColor.opacity(0.14) : .clear,
                      in: RoundedRectangle(cornerRadius: 11)).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(current == index ? .isSelected : [])
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Настройки").font(.system(size: 22, weight: .bold))
        .padding(.leading, 10).padding(.bottom, 15)
      links(generalPages)
      Text("Языковые модели").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
        .padding(.leading, 10).padding(.top, 17).padding(.bottom, 3)
      links(modelPages)
      AppFooter().padding(.horizontal, 8)
    }.padding(.horizontal, 12).padding(.vertical, 18).frame(width: 222)
      .background(LinearGradient(colors: [.cyan.opacity(0.08), .indigo.opacity(0.09)],
                                 startPoint: .top, endPoint: .bottom).ignoresSafeArea())
  }

  private var menu: some View {
    Menu {
      ForEach(generalPages + modelPages, id: \.self) { index in
        if index == 4 { Divider() }
        Button { page = index } label: {
          Label(sections[index].title, systemImage: current == index ? "checkmark" : sections[index].symbol)
        }
      }
    } label: {
      HStack(spacing: 8) {
        Text(sections[current].title).font(.title3.bold())
        Image(systemName: "chevron.down").font(.body.weight(.medium))
      }.frame(minHeight: 34).contentShape(Rectangle())
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityLabel("Раздел настроек").accessibilityValue(sections[current].title)
  }

  var body: some View {
    GeometryReader { bounds in
      let wide = bounds.size.width >= 744 && bounds.size.height >= 540
      let margin: CGFloat = bounds.size.width < 520 ? 16 : 26
      let contentWidth = bounds.size.width - (wide ? 223 : 0) - 2 * margin
      HStack(spacing: 0) {
        if wide { sidebar; Divider() }
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 12) {
            if wide { Text(sections[current].title).font(.system(size: 23, weight: .bold)) }
            else { menu }
            Spacer(minLength: 4)
            Button("Готово", action: close).actionStyle(!modelPages.contains(current) ? .accentColor : nil)
              .keyboardShortcut(.cancelAction).help("Вернуться к работе (Esc)")
          }
          if bounds.size.height > 560 {
            Text(sections[current].hint).font(.body).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
          }
          Divider().padding(.vertical, 14)
          if modelPages.contains(current) {
            LanguageSettings(edits: edits, tab: current - 4).id(current)
          } else {
            ScrollView {
              VStack(alignment: .leading, spacing: 16) {
                switch current {
                case 1: automatic
                case 2: recognition
                case 3: ConnectSettings(meeting: meeting, columns: contentWidth >= 760).toggleStyle(.switch)
                case Self.updatesPage: UpdateSettings(updates: session.updates, session: session)
                default: recording
                }
              }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }.id(current)
          }
          if !modelPages.contains(current) || recordingStatus != nil {
            Divider().padding(.vertical, 12)
            if let recordingStatus {
              HStack {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(recordingStatus).monospacedDigit()
              }
            } else if current == 3 && (meeting.editingSite || !meeting.prepared) && meeting.options.available {
              Text("Подтвердите адрес сайта в форме подключения.").foregroundStyle(.secondary)
            } else {
              Label("Изменения сохраняются автоматически", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
            }
          }
        }.padding(.horizontal, margin).padding(.top, 16).padding(.bottom, 14)
          .frame(maxWidth: modelPages.contains(current) && current >= 5 ? .infinity : 1040).frame(maxWidth: .infinity)
      }.controlSize(.large)
    }.background(Color(nsColor: .windowBackgroundColor).overlay(Color.primary.opacity(0.025)))
  }
  private var recording: some View {
    Group {
      Text("Папка для записей").font(.title3.bold())
      VStack(spacing: 14) {
        HStack(spacing: 12) {
          Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(.cyan.gradient)
          VStack(alignment: .leading, spacing: 3) {
            Text(folder.url.lastPathComponent.isEmpty ? "/" : folder.url.lastPathComponent).font(
              .headline
            ).lineLimit(1).truncationMode(.middle)
            Text((folder.url.path as NSString).abbreviatingWithTildeInPath).font(.body)
              .foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(
                .middle)
          }.frame(maxWidth: .infinity, alignment: .leading).help(folder.url.path)
          Button("Выбрать…", action: choose).actionStyle()
        }
        Divider()
        HStack {
          Button("Открыть в Finder", action: reveal).actionStyle()
          Spacer()
          Button("По умолчанию") { folder.reset() }.actionStyle().disabled(folder.isDefault)
        }
      }.padding(16).settingsPanel()
      Text("Новая папка используется со следующей записи. Готовые файлы останутся на месте.").font(
        .callout
      ).foregroundStyle(.secondary)
      Text("Формат и дорожки").font(.title3.bold()).padding(.top, 4)
      VStack(spacing: 12) {
        HStack {
          Text("Формат")
          Spacer()
          Text("M4A · AAC · 48 кГц").foregroundStyle(.secondary)
        }
        Divider()
        HStack {
          Text("Микрофон и система")
          Spacer()
          Text("Микс и две дорожки").foregroundStyle(.secondary)
        }
      }.padding(16).settingsPanel()
      Text("При записи с двух источников вы получите общий микс и отдельную дорожку для каждого. Источники можно переключать во время записи.").foregroundStyle(.secondary).font(
        .callout)
    }
  }
  private var automatic: some View {
    Group {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label("Пауза без речи", systemImage: "timer").font(.headline)
          Spacer()
          Picker("Пауза", selection: $stopAfter) {
            ForEach([15, 30, 60, 120], id: \.self) { n in Text(String(n) + " с").tag(n) }
          }.labelsHidden().fixedSize().disabled(filter.locked)
        }
        Text(
          "На главном экране в колонке «Авто» выберите, чья речь запускает и продлевает запись. После паузы VoXcribe сохранит все дорожки, отмеченные в колонке «В запись»."
        ).foregroundStyle(.secondary).font(.body).fixedSize(horizontal: false, vertical: true)
      }.padding(16).settingsPanel()
      if filter.locked {
        Label("Чтобы изменить паузу или выбрать приложения, выключите автозапись.", systemImage: "lock")
          .foregroundStyle(.secondary)
      }
      if !transcription.autoReady {
        VStack(alignment: .leading, spacing: 10) {
          Text("Для автозаписи нужны GigaAM-v4 и Silero VAD.")
          Button("Перейти к моделям") { page = 2 }.actionStyle()
        }.padding(16).settingsPanel()
      }
      AppChoices(filter: filter)
    }
  }
  private var recognition: some View {
    Group {
      LivePreferences().padding(16).settingsPanel()
      VStack(alignment: .leading, spacing: 6) {
        SettingSwitch(
          title: "Расшифровывать после сохранения", isOn: $transcription.autoTranscribe
        )
        .font(.headline)
        Text("Для записей без живой транскрипции. Микрофон и системный звук распознаются отдельно.")
          .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider().padding(.vertical, 4)
        SettingSwitch(title: "Пропускать участки без речи", isOn: $transcription.useVAD)
        Text(transcription.models.contains { $0.id == .vad && $0.installed }
          ? "Silero VAD находит речь в записях и импортированных файлах. Если пропадают тихие реплики, отключите эту опцию."
          : "Установите Silero VAD, чтобы пропускать участки без речи. Пока обрабатывается вся дорожка.")
          .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if transcription.autoTranscribe
          && !transcription.models.contains(where: { $0.installed && $0.id != .vad })
        {
          Label("Установите модель распознавания.", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(16).settingsPanel()
      HStack {
        Text("Модели").font(.title3.bold())
        Spacer()
        Button {
          transcription.reopenSetup()
        } label: {
          Label("Выбрать модели…", systemImage: "checklist")
        }.actionStyle().disabled(transcription.download != nil)
      }
      VStack(alignment: .leading, spacing: 14) {
        Text(transcription.canTranscribe
          ? "Нажмите на название модели, чтобы использовать её по умолчанию."
          : "Для расшифровки скачайте GigaAM-v4 или одну из моделей Whisper.")
          .foregroundStyle(.secondary)
        ModelPicker(job: transcription, manage: true)
      }.padding(16).settingsPanel()
      Text("Сохранение текста").font(.title3.bold())
      VStack(alignment: .leading, spacing: 12) {
        Label("TXT и JSON рядом с исходником", systemImage: "doc.plaintext").font(.headline)
        Text(
          "TXT содержит текст с таймкодами. В JSON остаются исходный текст и разметка для подсветки и сравнения правок. При совпадении имён добавляется номер."
        ).foregroundStyle(.secondary).font(.body)
      }.padding(16).settingsPanel()
    }
  }
}

private struct PendingChange: View {
  @ObservedObject var edits: LanguageEdits
  let tab: Int

  var body: some View {
    if edits.changed(tab) {
      Circle().fill(Color.accentColor).frame(width: 7, height: 7)
        .accessibilityLabel("Есть несохранённые изменения")
        .help("Есть несохранённые изменения")
    }
  }
}

private struct AppChoices: View {
  @ObservedObject var filter: AppFilter
  private func pick() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowsMultipleSelection = true
    panel.title = "Приложения для автозаписи"
    panel.prompt = "Добавить"
    panel.level = .modalPanel
    guard panel.runModal() == .OK else { return }
    for url in panel.urls {
      if let id = Bundle(url: url)?.bundleIdentifier {
        filter.add(id, name: url.deletingPathExtension().lastPathComponent)
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Звук приложений").font(.title3.bold())
      Picker("Системный звук", selection: $filter.restricted) {
        Text("Все приложения").tag(false)
        Text("Только выбранные").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
      if filter.restricted {
        if filter.selected.isEmpty {
          Text("Добавьте хотя бы одно приложение.").foregroundStyle(.secondary)
        } else {
          VStack(spacing: 6) {
            ForEach(filter.selected.keys.sorted(), id: \.self) { id in
              HStack {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                  Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
                    width: 24, height: 24)
                }
                Text(filter.selected[id] ?? id).lineLimit(1).help(id)
                Spacer()
                Button {
                  filter.remove(id)
                } label: {
                  Image(systemName: "minus")
                }.actionStyle(icon: true).help("Убрать из списка").accessibilityLabel(
                  "Убрать из списка: " + (filter.selected[id] ?? id))
              }
            }
          }.padding(10).frame(maxWidth: .infinity)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
        }
        HStack {
          Button("Добавить…", action: pick).actionStyle()
          Menu {
            ForEach(
              NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular
                  && $0.bundleIdentifier != Bundle.main.bundleIdentifier
                  && $0.bundleIdentifier != nil
              }, id: \.processIdentifier
            ) { app in
              if let id = app.bundleIdentifier {
                Button(app.localizedName ?? id) { filter.add(id, name: app.localizedName ?? id) }
                  .disabled(filter.selected[id] != nil)
              }
            }
          } label: {
            HStack(spacing: 6) {
              Text("Из запущенных")
              Image(systemName: "chevron.down").font(.caption)
            }
          }.menuStyle(.button).menuIndicator(.hidden).actionStyle()
        }
      }
    }.padding(16).settingsPanel().disabled(filter.locked)
    Text("Этот фильтр действует только при автозаписи. Микрофон по-прежнему слышит звуки вокруг.")
    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }
}
