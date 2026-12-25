import SwiftUI
import AppKit

struct UpdateSettings: View {
  @ObservedObject var updates: GitHubUpdates
  @ViewState private var showingScript = false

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
      ViewThatFits(in: .horizontal) {
        HStack { checkButton; Spacer(); lastCheck }
        VStack(alignment: .leading, spacing: 8) { checkButton; lastCheck }
      }
      Divider()
      SettingSwitch(title: "Автоматически проверять обновления", isOn: $updates.automatic)
      Text("При запуске и раз в сутки VoXcribe проверяет выпуски на GitHub, включая предварительные. Установка выполняется вручную.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).settingsPanel()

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
      Text("Завершите запись и выйдите из VoXcribe через ⌘Q. Откройте DMG или распакуйте ZIP и замените приложение в папке «Программы».")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).settingsPanel()

    VStack(alignment: .leading, spacing: 12) {
      Label("Обновление через Терминал", systemImage: "terminal").font(.title3.bold())
      Text("Скрипт проверит версию, скачает новый выпуск, сверит SHA-256 и сохранит резервную копию приложения.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Button("Показать скрипт") { showingScript = true }.actionStyle()
    }.padding(18).settingsPanel()
      .sheet(isPresented: $showingScript) { UpdateScriptView() }
  }

  private var checkButton: some View {
    Button("Проверить сейчас") { updates.check() }
      .actionStyle(.accentColor).disabled(updates.checking)
  }

  @ViewBuilder private var lastCheck: some View {
    if let date = updates.checkedAt {
      Text("Последняя проверка · " + date.formatted(date: .abbreviated, time: .shortened))
        .foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
    }
  }
}

private struct UpdateScriptView: View {
  @Environment(\.dismiss) private var dismiss
  @ViewState private var copied = false
  private let script = UpdateScript.text(app: Bundle.main.bundleURL)

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Скрипт обновления", systemImage: "terminal").font(.title2.bold())
      Text("Скопируйте скрипт, завершите запись и выйдите из VoXcribe через ⌘Q. Вставьте скрипт в Терминал и нажмите Return. Обновится эта копия приложения.")
        .fixedSize(horizontal: false, vertical: true)
      ScrollView([.vertical, .horizontal]) {
        Text(verbatim: script).font(.system(.body, design: .monospaced)).textSelection(.enabled)
          .fixedSize().padding(14)
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).settingsPanel()
      HStack {
        Button("Закрыть") { dismiss() }.actionStyle().keyboardShortcut(.cancelAction)
        Spacer()
        Button(copied ? "Скопировано" : "Скопировать скрипт") {
          NSPasteboard.general.clearContents()
          copied = NSPasteboard.general.setString(script, forType: .string)
        }.actionStyle(.accentColor)
      }
    }.padding(22).workspaceDialog(minimumWidth: 640)
  }
}

enum UpdateScript {
  static func text(app: URL) -> String {
    let path = app.path.replacingOccurrences(of: "'", with: "'\\''")
    return #"""
    /bin/bash -s -- '\#(path)' <<'VOXCRIBE_UPDATE'
    set -euo pipefail
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    app=$1
    stop() { echo "$1" >&2; exit 1; }
    idle() {
      if pgrep -x VoXcribe >/dev/null; then
        stop "Сначала завершите запись и выйдите из VoXcribe через ⌘Q."
      fi
    }
    idle
    [[ -d "$app" && ! -L "$app" && -w "$(dirname "$app")" ]] || stop "Проверьте путь к приложению и права на папку."
    info=$("$app/Contents/MacOS/VoXcribe" --check-update)
    if [[ "$info" == current ]]; then echo "Новых версий нет."; exit 0; fi
    read -r version sha <<< "$info"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$sha" =~ ^[a-f0-9]{64}$ ]] || stop "Неверные данные выпуска."
    url="https://github.com/lesa80/VoXcribe/releases/download/v$version/VoXcribe-$version.zip"
    dir=$(mktemp -d "$(dirname "$app")/.VoXcribe-XXXXXXXX")
    backup="$dir/previous.app.backup"
    cleanup() {
      if [[ -d "$backup" && ! -e "$app" ]]; then mv "$backup" "$app"; fi
      if [[ -d "$backup" ]]; then echo "Резервная копия: $backup"; fi
      rm -f "$dir/update.zip"
      rmdir "$dir" 2>/dev/null || true
    }
    trap cleanup EXIT
    curl -q -fL --proto '=https' --proto-redir '=https' "$url" -o "$dir/update.zip"
    printf '%s  %s\n' "$sha" "$dir/update.zip" | shasum -a 256 -c -
    ditto -x -k "$dir/update.zip" "$dir"
    next="$dir/VoXcribe.app"
    [[ -d "$next" && ! -L "$next" ]] || stop "В архиве нет приложения."
    codesign --verify --deep --strict "$next"
    plist="$next/Contents/Info.plist"
    [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == app.voxcribe.macos ]] || stop "Неизвестное приложение."
    [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" ]] || stop "Версия не совпадает."
    idle
    mv "$app" "$backup"
    mv "$next" "$app"
    open "$app"
    VOXCRIBE_UPDATE
    """#
  }
}
