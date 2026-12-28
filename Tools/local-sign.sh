#!/bin/bash
# Only sign the staged app, after verification of the release ZIP and bundle.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
fail() { echo "$1" >&2; exit 1; }
[[ $# == 2 ]] || fail 'Укажите установленную версию или --enable и подготовленную копию VoXcribe.'
old=$1
next=$2
config="$HOME/Library/Application Support/VoXcribe/LocalSigning/identity"
marker=Contents/Resources/LocalSigning.id
[[ -f "$config" && ! -L "$config" && -O "$config" ]] || fail 'Не найден отпечаток локального сертификата VoXcribe.'
pin=$(cat "$config")
[[ "$pin" =~ ^[A-F0-9]{40}$ ]] || fail 'Некорректный отпечаток сертификата VoXcribe.'
requirement="identifier \"app.voxcribe.macos\" and certificate leaf = H\"$pin\""
verify_local() {
  [[ -f "$1/$marker" && ! -L "$1/$marker" ]] && cmp -s "$config" "$1/$marker" ||
    fail 'Сертификат этой копии VoXcribe отличается от выбранного на Mac.'
  codesign --verify --deep --strict -R="$requirement" "$1"
}
if [[ "$old" != --enable ]]; then
  verify_local "$old"
  [[ ! "$next" -ef "$old" ]] || fail 'Нельзя изменять работающую копию.'
fi
[[ -d "$next" && ! -L "$next" && ! -L "$next/Contents" && ! -L "$next/Contents/Resources" &&
   ! -e "$next/$marker" && ! -L "$next/$marker" ]] || fail 'Нужен исходный пакет VoXcribe без локальной подписи.'
plist="$next/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == app.voxcribe.macos &&
   "$(plutil -extract CFBundleExecutable raw "$plist")" == VoXcribe &&
   -f "$next/Contents/Resources/local-sign.sh" && -f "$next/Contents/Resources/update.sh" ]] ||
   fail 'Выпуск не поддерживает локальную подпись VoXcribe.'
codesign --verify --deep --strict "$next"
cp "$config" "$next/$marker"
codesign --force --sign "$pin" --timestamp=none --requirements="=designated => $requirement" "$next" ||
  fail 'Не удалось подписать VoXcribe. Проверьте доступ к ключу VoXcribe Local Signing.'
verify_local "$next"
