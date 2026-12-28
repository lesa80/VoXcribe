#!/bin/bash
# Opt in on this Mac only. Sign a verified staging copy, never the live bundle.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
ulimit -c 0
[[ "$EUID" != 0 && $# == 1 && "${1##*/}" == VoXcribe.app ]] ||
  { echo 'Запустите без sudo и укажите путь к VoXcribe.app.' >&2; exit 1; }
tools=$(cd "$(dirname "$0")" && pwd -P)
source "$tools/release.sh"
signer="$tools/local-sign.sh"
cd -P "$(dirname "$1")"
app="$PWD/VoXcribe.app"
verify_voxcribe "$app"
[[ -f "$app/Contents/Resources/local-sign.sh" && -f "$app/Contents/Resources/update.sh" ]] ||
  { echo 'Требуется VoXcribe 0.21.1 или новее.' >&2; exit 1; }
if [[ -f "$app/Contents/Resources/LocalSigning.id" ]]; then
  echo "У этой копии уже включена локальная подпись."
  exit 0
fi
for pid in $(pgrep -x VoXcribe || true); do
  if [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/VoXcribe" ]]; then
    echo "Сначала выйдите из VoXcribe через ⌘Q." >&2
    exit 1
  fi
done
if [[ ! -f "$HOME/Library/Application Support/VoXcribe/LocalSigning/identity" ]]; then
  /usr/bin/swift -suppress-warnings "$tools/LocalIdentity.swift"
fi
prepare_voxcribe_stage
ditto "$app" "$stage/VoXcribe.app"
install_voxcribe --enable-local
echo "Локальная подпись включена. Откройте VoXcribe и подтвердите разрешения в macOS."
