import AppKit
import SwiftUI

struct SettingsView: View {
  @ObservedObject var meeting: Conference
  @ObservedObject var folder: RecordingFolder
  @ObservedObject var filter: AppFilter
  @ObservedObject var transcription: Transcription
  @AppStorage("stopAfter") private var stopAfter = 30
  @AppStorage("settingsPage") private var page = 0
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

  let sections = ["Запись", "Автозапись", "Транскрибация", "Интеграции"]
  let icons = ["mic.fill", "waveform", "text.alignleft", "puzzlepiece.extension.fill"]
  let colors: [Color] = [.blue, .purple, .teal, .indigo]
  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Настройки").font(.system(size: 20, weight: .bold))
        .padding(.leading, 7).padding(.bottom, 16)
      ForEach(0..<sections.count, id: \.self) { index in
        Button {
          page = index
        } label: {
          HStack(spacing: 9) {
            Image(systemName: icons[index]).font(.system(size: 13, weight: .medium))
              .foregroundStyle(.white)
              .frame(width: 25, height: 25).background(
                colors[index].gradient, in: RoundedRectangle(cornerRadius: 7))
            Text(sections[index]).font(
              .system(size: 13, weight: page == index ? .semibold : .regular)
            ).lineLimit(1)
            Spacer(minLength: 0)
          }.padding(7).frame(maxWidth: .infinity).background(
            page == index ? Color.accentColor.opacity(0.14) : .clear,
            in: RoundedRectangle(cornerRadius: 11)
          ).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      Spacer()
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
        VStack(alignment: .leading, spacing: 2) {
          Text("VoXcribe").font(.headline)
          Text(
            "Версия "
              + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? "")
          ).font(.caption).foregroundStyle(.secondary)
        }
      }.padding(.horizontal, 6)
    }.padding(.horizontal, 12).padding(.vertical, 18).frame(width: 198)
      .background(
        LinearGradient(
          colors: [.cyan.opacity(0.08), .indigo.opacity(0.09)], startPoint: .top,
          endPoint: .bottom
        ).ignoresSafeArea())
  }
  var body: some View {
    GeometryReader { bounds in
      let wide = bounds.size.width >= 670
      let margin: CGFloat = bounds.size.width < 460 ? 16 : 22
      HStack(spacing: 0) {
        if wide {
          sidebar
          Divider()
        }
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text(wide && sections.indices.contains(page) ? sections[page] : "Настройки")
              .font(.system(size: 22, weight: .bold))
            Spacer()
            Button("Готово", action: close).actionStyle(.accentColor)
              .keyboardShortcut(.cancelAction).help("Вернуться к работе (Esc)")
          }.padding(.bottom, 14)
          if !wide {
            Picker("Раздел настроек", selection: $page) {
              ForEach(sections.indices, id: \.self) { index in
                Text(sections[index]).tag(index)
              }
            }.labelsHidden().pickerStyle(.menu).padding(.bottom, 16)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              if page == 1 {
                automatic
              } else if page == 2 {
                recognition
              } else if page == 3 {
                ConnectSettings(meeting: meeting, columns: bounds.size.width >= 930).toggleStyle(
                  .switch)
              } else {
                recording
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
          }.id(page)
          Divider().padding(.vertical, 12)
          HStack {
            if let recordingStatus {
              Circle().fill(.red).frame(width: 7, height: 7)
              Text(recordingStatus).monospacedDigit().lineLimit(1)
            } else {
              Text(
                page == 3 && (meeting.editingSite || !meeting.prepared) && meeting.options.available
                  ? "Подтвердите настройки сайта в форме" : "Изменения сохраняются сразу")
            }
            Spacer()
            if !wide,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String
            {
              Text("VoXcribe " + version)
            }
          }.foregroundStyle(.secondary).font(.caption)
        }.padding(.horizontal, margin).padding(.top, 16).padding(.bottom, 14)
          .frame(maxWidth: 950).frame(maxWidth: .infinity)
      }
    }.background(Color(nsColor: .windowBackgroundColor).overlay(Color.primary.opacity(0.025)))
  }
  private var recording: some View {
    Group {
      Text("Папка для записей").font(.headline)
      VStack(spacing: 14) {
        HStack(spacing: 12) {
          Image(systemName: "folder.fill").font(.system(size: 30)).foregroundStyle(.cyan.gradient)
          VStack(alignment: .leading, spacing: 3) {
            Text(folder.url.lastPathComponent.isEmpty ? "/" : folder.url.lastPathComponent).font(
              .headline
            ).lineLimit(1).truncationMode(.middle)
            Text((folder.url.path as NSString).abbreviatingWithTildeInPath).font(.callout)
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
      Text("Формат и дорожки").font(.headline).padding(.top, 4)
      VStack(spacing: 12) {
        HStack {
          Text("Формат")
          Spacer()
          Text("M4A · AAC · 48 кГц").foregroundStyle(.secondary)
        }
        Divider()
        HStack {
          Text("Два источника")
          Spacer()
          Text("Микс и две дорожки").foregroundStyle(.secondary)
        }
      }.padding(16).settingsPanel()
      Text("Источники можно переключать во время записи.").foregroundStyle(.secondary).font(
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
          "Silero VAD ищет голос, затем GigaAM-v4 проверяет слова. После паузы VoXcribe сохраняет фрагмент и ждёт следующую фразу."
        ).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
      }.padding(16).settingsPanel()
      if !transcription.autoReady {
        Button("Установить модели для автозаписи") { page = 2 }.actionStyle()
      }
      AppChoices(filter: filter)
    }
  }
  private var recognition: some View {
    Group {
      VStack(alignment: .leading, spacing: 6) {
        SettingSwitch(
          title: "Транскрибировать после сохранения", isOn: $transcription.autoTranscribe
        )
        .font(.headline)
        Text("Для ручных записей и автозаписи. Микрофон и системный звук распознаются отдельно.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider().padding(.vertical, 4)
        SettingSwitch(title: "Пропускать паузы с помощью Silero VAD", isOn: $transcription.useVAD)
        Text(transcription.models.contains { $0.id == .vad && $0.installed }
          ? "Для записей и импорта. Если пропадают тихие реплики, отключите эту опцию и распознайте заново."
          : "Установите Silero VAD, чтобы пропускать участки без речи. Пока обрабатывается вся дорожка.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if transcription.autoTranscribe
          && !transcription.models.contains(where: { $0.installed && $0.id != .vad })
        {
          Label("Установите модель распознавания.", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(16).settingsPanel()
      HStack {
        Text("Модели").font(.headline)
        Spacer()
        Button {
          transcription.reopenSetup()
        } label: {
          Label("Выбрать модели…", systemImage: "checklist")
        }.actionStyle().disabled(transcription.download != nil)
      }
      VStack(alignment: .leading, spacing: 14) {
        ModelPicker(job: transcription, manage: true)
        Text(
          !transcription.models.contains(where: { $0.installed && $0.id != .vad })
            ? "Для транскрибации загрузите GigaAM-v4 или одну из моделей Whisper."
            : transcription.engine == "giga"
              ? "GigaAM-v4 распознаёт русскую речь."
              : "Whisper поддерживает несколько языков. Если язык неизвестен, выберите автоопределение."
        ).foregroundStyle(.secondary).font(.callout)
      }.padding(16).settingsPanel()
      Text("Сохранение текста").font(.headline)
      VStack(alignment: .leading, spacing: 12) {
        Label("TXT и JSON рядом с исходником", systemImage: "doc.plaintext").font(.headline)
        Text(
          "TXT содержит текст с таймкодами. В JSON остаются исходный текст и разметка для подсветки и сравнения правок. При совпадении имён добавляется номер."
        ).foregroundStyle(.secondary).font(.callout)
      }.padding(16).settingsPanel()
      Label("Распознавание и проверка голоса выполняются на этом Mac.", systemImage: "lock.fill")
        .font(.callout).foregroundStyle(.secondary)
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
      Text("Системный звук").font(.headline)
      Picker("Системный звук", selection: $filter.restricted) {
        Text("Все приложения").tag(false)
        Text("Только выбранные").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
      if filter.restricted {
        if filter.selected.isEmpty {
          Text("Добавьте хотя бы одно приложение.").foregroundStyle(.secondary)
        } else {
          ScrollView {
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
            }.padding(10)
          }.frame(maxWidth: .infinity).frame(height: filter.selected.count == 1 ? 50 : 88)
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
    Text(
      filter.locked
        ? "Для изменения паузы и фильтра выключите автозапись."
        : "Фильтр действует только в авторежиме. Микрофон слышит звуки вокруг, в том числе из динамиков."
    )
    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }
}
