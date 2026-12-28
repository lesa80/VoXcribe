#!/bin/bash
# Shared by package.sh and the standalone updater generated below.
set -euo pipefail

verify_voxcribe() {
  local bundle="$1"
  [[ -d "$bundle" && ! -L "$bundle" ]] || return 1
  local identifier
  identifier=$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist") || return 1
  if [[ "$identifier" != app.voxcribe.macos ]]; then
    [[ "${2:-}" == installed && "$identifier" == app.voxcribe.prototype ]] || return 1
  fi
  codesign --verify --deep --strict "$bundle"
}

prepare_voxcribe_stage() {
  target="$PWD/VoXcribe.app"
  backup="$PWD/.previous.app.backup"
  stage=$(mktemp -d "$PWD/.stage.XXXXXX")
  trap cleanup_voxcribe_stage EXIT
}
cleanup_voxcribe_stage() {
  if [[ -d "$stage/active" ]]; then
    if [[ -e "$target" ]] || ! mv "$stage/active" "$target"; then
      echo "Резервная копия сохранена в $stage/active" >&2
      return 1
    fi
  fi
  rm -rf "$stage"
}

install_voxcribe() {
  local next="$stage/VoXcribe.app"
  verify_voxcribe "$next"
  [[ ! -L "$target" && ! -L "$backup" ]]
  if [[ -e "$target" ]]; then
    verify_voxcribe "$target" installed
    if [[ -e "$backup" ]]; then verify_voxcribe "$backup" installed; fi
    local current incoming
    current=$(plutil -extract CFBundleVersion raw "$target/Contents/Info.plist")
    incoming=$(plutil -extract CFBundleVersion raw "$next/Contents/Info.plist")
    if [[ ! "$current" =~ ^[0-9]+$ || ! "$incoming" =~ ^[0-9]+$ || "$current" -gt "$incoming" ]]; then
      echo "Проверьте номер сборки. Понижение версии отменено." >&2
      return 1
    fi
    local pid
    for pid in $(pgrep -x VoXcribe || true); do
      if [[ "$(ps -p "$pid" -o comm=)" == "$target/Contents/MacOS/VoXcribe" ]]; then
        echo "Перед заменой этой копии выйдите из VoXcribe через ⌘Q." >&2
        return 1
      fi
    done
    if [[ -e "$target/Contents/Resources/LocalSigning.id" ]]; then
      /bin/bash -p "$target/Contents/Resources/local-sign.sh" "$target" "$next"
    elif [[ "${1:-}" == --enable-local ]]; then
      /bin/bash -p "$signer" --enable "$next"
    fi
    mv "$target" "$stage/active"
    mv "$next" "$target"
    # Preserve the previous version when rebuilding the same build number.
    if [[ "$current" != "$incoming" || ! -e "$backup" ]]; then
      if [[ -d "$backup" ]]; then mv "$backup" "$stage/retired"; fi
      mv "$stage/active" "$backup"
    else
      mv "$stage/active" "$stage/retired"
    fi
  else
    if [[ "${1:-}" == --enable-local ]]; then /bin/bash -p "$signer" --enable "$next"; fi
    mv "$next" "$target"
  fi
}

update_voxcribe() {
  cd "$(dirname "$0")"
  if pgrep -x VoXcribe >/dev/null; then
    echo "Завершите запись, выйдите из VoXcribe через ⌘Q и повторно откройте этот файл."
    exit 1
  fi
  printf '%s  %s\n' "$2" "$1" | shasum -a 256 -c -
  prepare_voxcribe_stage
  ditto -x -k "$1" "$stage"
  install_voxcribe
  open "$target"
}

write_voxcribe_updater() {
  local template="$1" archive="$2" output="$3" checksum
  [[ "${archive##*/}" =~ ^VoXcribe-[0-9]+\.[0-9]+\.[0-9]+\.zip$ ]]
  checksum=$(shasum -a 256 "$archive" | awk '{print $1}')
  cat "$template" > "$output"
  printf '\nupdate_voxcribe "%s" "%s"\n' "${archive##*/}" "$checksum" >> "$output"
  chmod +x "$output"
}
