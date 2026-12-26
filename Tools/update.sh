#!/bin/bash
# Run with macOS Bash. Only the installed VoXcribe chooses the release and its digest.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

fail() { printf '%s\n' "$1" >&2; exit 1; }

usage() {
  echo 'Использование: update.sh [--check | --no-open] [путь к VoXcribe.app]'
  echo '  --check     Только проверить версию на GitHub'
  echo '  --no-open   Обновить без запуска приложения'
}

verify_app() {
  local bundle="$1" plist="$1/Contents/Info.plist"
  [[ -d "$bundle" && ! -L "$bundle" && -x "$bundle/Contents/MacOS/VoXcribe" ]] ||
    fail "Проверьте путь к VoXcribe.app — $bundle"
  [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == app.voxcribe.macos &&
     "$(plutil -extract CFBundleExecutable raw "$plist")" == VoXcribe ]] ||
    fail "Неверный идентификатор приложения."
  codesign --verify --deep --strict "$bundle" || fail "Не удалось проверить подпись приложения."
}

require_idle() {
  local pid path
  for pid in $(pgrep -x VoXcribe || true); do
    path=$(ps -p "$pid" -o comm= 2>/dev/null || true)
    if [[ -z "$path" || "$path" == "$app/Contents/MacOS/VoXcribe" || "$mode" != --no-open ]]; then
      fail "Сначала завершите запись и обработку, затем выйдите из VoXcribe через ⌘Q."
    fi
  done
}

cleanup() {
  if [[ -d "$stage/previous.app.backup" ]]; then
    if [[ ! -e "$app" && ! -L "$app" ]]; then
      mv "$stage/previous.app.backup" "$app" || true
    fi
    if [[ -d "$stage/previous.app.backup" ]]; then
      printf 'Резервная копия сохранена в %s\n' "$stage/previous.app.backup"
    fi
  fi
  rm -f "$stage/update.zip"
  rm -rf "$stage/files"
  rmdir "$stage" 2>/dev/null || true
}

main() {
  mode=update
  case "${1:-}" in
    -h|--help) usage; return ;;
    --check|--no-open) mode=$1; shift ;;
    -*) usage >&2; exit 2 ;;
  esac
  if (( $# > 1 )); then usage >&2; exit 2; fi
  [[ $(uname -s) == Darwin ]] || fail "Скрипт предназначен для macOS."
  (( EUID != 0 )) || fail "Запустите команду от своего имени без sudo."
  if (( $# == 1 )); then
    app=${1%/}
  else
    app=
    for candidate in /Applications/VoXcribe.app "$HOME/Applications/VoXcribe.app"; do
      [[ -d "$candidate" ]] || continue
      [[ -z "$app" ]] || fail "Найдены две копии VoXcribe. Укажите путь к нужной копии последним аргументом."
      app=$candidate
    done
    [[ -n "$app" ]] || fail "В «Программах» нет VoXcribe. Укажите путь к VoXcribe.app последним аргументом."
  fi
  [[ "$app" == *.app ]] || fail "Укажите путь к приложению .app."
  [[ "$app" == /* ]] || app="$PWD/$app"
  parent=$(cd -P "$(dirname "$app")" && pwd -P)
  app="$parent/$(basename "$app")"
  if [[ "$mode" != --check ]]; then require_idle; fi
  verify_app "$app"
  original=$(stat -f '%d:%i' "$app")
  installed=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
  [[ "$installed" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || fail "Неизвестная версия VoXcribe."
  (( BASH_REMATCH[1] > 0 || BASH_REMATCH[2] > 19 || (BASH_REMATCH[2] == 19 && BASH_REMATCH[3] >= 20) )) ||
    fail "Для версий до 0.19.20 скачайте обновление вручную со страницы https://github.com/lesa80/VoXcribe/releases"
  printf 'Проверяю VoXcribe %s в %s\n' "$installed" "$app"
  info=$("$app/Contents/MacOS/VoXcribe" --check-update)
  if [[ "$info" == current ]]; then echo "Новых версий нет."; return 0; fi
  [[ "$info" =~ ^([0-9]+\.[0-9]+\.[0-9]+)[[:blank:]]([a-f0-9]{64})$ ]] ||
    fail "Не удалось проверить данные выпуска."
  version=${BASH_REMATCH[1]}
  sha=${BASH_REMATCH[2]}
  printf 'Доступна версия %s\n' "$version"
  if [[ "$mode" == --check ]]; then return 0; fi
  [[ -w "$parent" ]] || fail "Нет прав на запись в $parent. Обновите приложение вручную."
  stage=$(mktemp -d "$parent/.VoXcribe-XXXXXXXX")
  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM
  mkdir "$stage/files"
  curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 \
    "https://github.com/lesa80/VoXcribe/releases/download/v$version/VoXcribe-$version.zip" -o "$stage/update.zip"
  actual=$(shasum -a 256 < "$stage/update.zip")
  [[ "${actual%% *}" == "$sha" ]] || fail "Контрольная сумма ZIP не совпала. Обновление отменено."
  ditto -x -k "$stage/update.zip" "$stage/files"
  next="$stage/files/VoXcribe.app"
  verify_app "$next"
  [[ "$(plutil -extract CFBundleShortVersionString raw "$next/Contents/Info.plist")" == "$version" ]] ||
    fail "Версия в архиве не совпала с выпуском."
  require_idle
  [[ "$(stat -f '%d:%i' "$app")" == "$original" && ! -L "$app" ]] ||
    fail "Приложение уже изменилось. Повторите проверку."
  mv "$app" "$stage/previous.app.backup"
  mv "$next" "$app"
  echo "Установлен VoXcribe $version."
  if [[ "$mode" != --no-open ]]; then open "$app"; fi
}

main "$@"
