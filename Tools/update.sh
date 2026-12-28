#!/bin/bash
# Run with macOS Bash. The public check never needs a GitHub account.
set -euo pipefail
caller_path=${PATH:-}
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

# VoXcribe 0.19.20–0.19.25 did not distinguish a quota error from other HTTP errors.
# Confirm the public REST quota before using a signed-in account on those versions.
legacy_quota_exhausted() {
  local remaining
  remaining=$(curl -qfsS --proto '=https' --max-time 12 "https://api.github.com/rate_limit" |
    plutil -extract resources.core.remaining raw -) || return 1
  [[ "$remaining" == 0 ]]
}

release_via_gh() {
  local gh result filter
  # Locate gh on the caller's PATH (including Homebrew) without changing the
  # restricted PATH for any other program used during installation.
  gh=$(PATH="$caller_path:/opt/homebrew/bin:/usr/local/bin" type -P gh) || gh=
  [[ "$gh" == /* && -x "$gh" ]] ||
    fail "Лимит GitHub API исчерпан. GitHub CLI (gh) не найден. Повторите проверку позже."
  export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GH_HOST=github.com
  unset GH_DEBUG
  "$gh" auth status --hostname github.com --active >/dev/null 2>&1 ||
    fail "Лимит GitHub API исчерпан. Проверьте вход через gh auth status --hostname github.com или повторите позже."
  echo "Лимит GitHub API исчерпан. Проверяю выпуски через GitHub CLI…" >&2
  # Match the fallback in GitHubRelease.parse: include prereleases, skip drafts, compare numeric
  # versions and require the exact uploaded ZIP and its SHA-256 from GitHub.
  filter='
    def parts: split(".") | map(tonumber);
    [ .[] | select(.draft == false)
      | select(.tag_name | test("^v(0|[1-9][0-9]*)([.](0|[1-9][0-9]*)){2}$"))
      | .version = (.tag_name | ltrimstr("v")) ]
    | max_by(.version | parts)
    | if . == null then "missing"
      elif (.version | parts) <= ("'"$installed"'" | parts) then "current"
      else .version as $v
        | [.assets[] | select(.state == "uploaded" and .name == ("VoXcribe-" + $v + ".zip"))][0].digest
        | if (. // "" | test("^sha256:[0-9a-f]{64}$")) then $v + " " + ltrimstr("sha256:")
          else "invalid" end
      end'
  result=$("$gh" api --hostname github.com 'repos/lesa80/VoXcribe/releases?per_page=100' --jq "$filter") ||
    fail "GitHub CLI не смог получить список выпусков. Повторите позже."
  case "$result" in
    missing) fail "На GitHub пока нет опубликованных версий VoXcribe." ;;
    invalid) fail "Нет ZIP с контрольной суммой SHA-256. Откройте страницу выпуска на GitHub." ;;
  esac
  printf '%s\n' "$result"
}

# Versions before 0.19.27 only know the releases API. Read the same manifest
# here for these clients. Newer apps share one Swift parser with the UI.
read_manifest() {
  jq -ers --arg installed "$installed" '
    def parts: split(".") | map(tonumber);
    def digest: type == "string" and test("\\A[0-9a-f]{64}\\z");
    if length != 1 then error("expected one manifest") else .[0] end
    | if (.version | type == "string" and test("\\A(0|[1-9][0-9]{0,8})([.](0|[1-9][0-9]{0,8})){2}\\z"))
          and (.prerelease | type == "boolean") and (.sha256.zip | digest) and (.sha256.dmg | digest)
      then if (.version | parts) > ($installed | parts) then .version + " " + .sha256.zip
           else "current" end
      else error("invalid manifest") end'
}

check_release() {
  local response code manifest
  if [[ "$installed" =~ ^0\.19\.2[0-6]$ ]] && type -P jq >/dev/null &&
     manifest=$(curl -qfsS --proto '=https' --max-time 12 --max-filesize 16384 \
       'https://raw.githubusercontent.com/lesa80/VoXcribe/main/latest.json'); then
    read_manifest <<< "$manifest" 2>/dev/null || fail "Неверные данные latest.json. Обновление отменено."
    return
  fi
  if response=$("$app/Contents/MacOS/VoXcribe" --check-update 2>&1); then
    printf '%s\n' "$response"
    return
  else
    code=$?
  fi
  if [[ "$code" == 75 ]] || {
    [[ "$installed" =~ ^0\.19\.2[0-5]$ && "$response" == "GitHub не ответил на запрос. Повторите проверку позже." ]] &&
      legacy_quota_exhausted
  }; then
    release_via_gh
  else
    fail "$response"
  fi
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
  info=$(check_release)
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
  if [[ -e "$app/Contents/Resources/LocalSigning.id" ]]; then
    /bin/bash -p "$app/Contents/Resources/local-sign.sh" "$app" "$next"
  fi
  require_idle
  [[ "$(stat -f '%d:%i' "$app")" == "$original" && ! -L "$app" ]] ||
    fail "Приложение уже изменилось. Повторите проверку."
  mv "$app" "$stage/previous.app.backup"
  mv "$next" "$app"
  echo "Установлен VoXcribe $version."
  if [[ "$mode" != --no-open ]]; then open "$app"; fi
}

main "$@"
