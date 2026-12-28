import SwiftUI
import AppKit

struct UpdateSettings: View {
  @ObservedObject var updates: GitHubUpdates
  let session: Session
  @ViewState private var copied = false
  private let command = UpdateCommand.text(app: Bundle.main.bundleURL)

  private var status: String {
    if updates.checking { return "Проверяем GitHub…" }
    if let error = updates.error { return error }
    guard let release = updates.latest else { return "Проверка ещё не выполнялась" }
    if release.newer(than: AppFooter.version ?? "") { return "Доступна версия " + release.version }
    return "Новых версий нет"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 14) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 5) {
          Text(AppFooter.title).font(.title2.bold())
          Text(status).foregroundStyle(updates.error == nil ? Color.primary : Color.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if let release = updates.latest, updates.error == nil, release.newer(than: AppFooter.version ?? "") {
        if let stage = updates.installation {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(stage)
            Spacer()
            Button("Отменить") { updates.cancelInstall() }.actionStyle()
          }
        } else if release.zip != nil && release.checksum != nil {
          Button {
            updates.install(in: session)
          } label: {
            Label("Обновить и перезапустить", systemImage: "arrow.down.circle.fill")
          }.actionStyle(.accentColor).disabled(updates.checking)
          Text("VoXcribe сохранит резервную копию приложения и откроет версию \(release.version).")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
          Text("Автоматическая установка недоступна. Скачайте выпуск вручную.").foregroundStyle(.secondary)
        }
        if let issue = updates.installIssue {
          Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack { checkButton; Spacer(); lastCheck }
        VStack(alignment: .leading, spacing: 8) { checkButton; lastCheck }
      }
      if AppUpdate.usesLocalSigning(Bundle.main.bundleURL) {
        Label("Локальная подпись включена", systemImage: "signature").font(.headline)
        Text("После проверки архива VoXcribe подпишет обновление вашим ключом из Связки ключей. При недоступном ключе установка остановится.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      SettingSwitch(title: "Автоматически проверять обновления", isOn: $updates.automatic)
      Text("VoXcribe проверяет выпуски GitHub при запуске, раз в сутки и при открытии этого раздела. Учитываются и предварительные версии. Установка начинается только по вашей команде.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).settingsPanel()
      .onAppear { updates.checkIfDue(openingSettings: true) }
      .onDisappear { updates.cancelInstall() }

    VStack(alignment: .leading, spacing: 12) {
      Label("Скачать с GitHub", systemImage: "arrow.down.circle").font(.title3.bold())
      Link("Сайт проекта", destination: GitHubRelease.project)
      if let release = updates.latest {
        Link("Последний выпуск · \(release.version)" + (release.prerelease ? " · предварительный" : ""),
             destination: release.page)
        HStack(spacing: 18) {
          if let dmg = release.dmg { Link("Скачать DMG", destination: dmg) }
          if let zip = release.zip { Link("Скачать ZIP", destination: zip) }
        }
      } else {
        Link("Последние выпуски", destination: GitHubRelease.releases)
      }
      Text(AppUpdate.usesLocalSigning(Bundle.main.bundleURL)
        ? "Ручная замена приложения из DMG или ZIP уберёт локальную подпись. Для её сохранения используйте кнопку обновления или команду ниже."
        : "Завершите запись и выйдите из VoXcribe через ⌘Q. Откройте DMG или распакуйте ZIP и замените приложение в папке «Программы».")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).settingsPanel()

    VStack(alignment: .leading, spacing: 12) {
      Label("Обновление через Терминал", systemImage: "terminal").font(.title3.bold())
      Text("Скопируйте команду, завершите запись и обработку, затем выйдите из VoXcribe через ⌘Q. Вставьте команду в Терминал и нажмите Return.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text(verbatim: command)
        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { commandActions }
        VStack(alignment: .leading, spacing: 12) { commandActions }
      }
      Text("Скрипт получит версию из latest.json на GitHub, проверит SHA-256 архива и сохранит резервную копию. Если файл недоступен, скрипт проверит выпуски через GitHub API и при исчерпании лимита попробует использовать авторизованный GitHub CLI.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).settingsPanel()
  }

  @ViewBuilder private var commandActions: some View {
    Button(copied ? "Скопировано" : "Скопировать команду") {
      NSPasteboard.general.clearContents()
      copied = NSPasteboard.general.setString(command, forType: .string)
    }.actionStyle(.accentColor).fixedSize()
      .task(id: copied) {
        guard copied else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        copied = false
      }
    if AppUpdate.usesLocalSigning(Bundle.main.bundleURL) {
      Button("Показать скрипт") {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/update.sh")])
      }.actionStyle()
    } else {
      Link("Скрипт на GitHub", destination: UpdateCommand.source).fixedSize()
    }
  }

  private var checkButton: some View {
    Button("Проверить сейчас") { updates.check() }
      .actionStyle().disabled(updates.checking || updates.installation != nil)
  }

  @ViewBuilder private var lastCheck: some View {
    if let date = updates.checkedAt {
      Text("Последняя проверка · " + date.formatted(date: .abbreviated, time: .shortened))
        .foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
    }
  }
}

enum UpdateCommand {
  // Pin the reviewed updater, while --check-update still selects the latest release.
  private static let revision = "098876a497d975d77f17ade73eed1e53dddc9b92"
  static let source = GitHubRelease.project.appendingPathComponent("blob/\(revision)/Tools/update.sh")

  static func text(app: URL) -> String {
    let path = app.path.replacingOccurrences(of: "'", with: "'\\''")
    if AppUpdate.usesLocalSigning(app) {
      return #"/bin/bash -p '\#(path)/Contents/Resources/update.sh' '\#(path)'"#
    }
    return #"(u=$(curl -qfsSL --proto '=https' https://raw.githubusercontent.com/lesa80/VoXcribe/\#(revision)/Tools/update.sh) && /bin/bash -c "$u" -- '\#(path)')"#
  }
}
