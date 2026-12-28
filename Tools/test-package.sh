#!/bin/bash
# Exercise rotation in a private copy. Never start the app or modify dist.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/release.sh
out="${VOXCRIBE_DIST:-$PWD/dist}"
if [[ -z "${VOXCRIBE_DIST:-}" && -f "$out/VoXcribe.app/Contents/Resources/LocalSigning.id" ]]; then
  out="$out/packages"
fi
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
zip="$out/VoXcribe-$version.zip"
updater="$out/Update-VoXcribe.command"
verify_voxcribe "$out/VoXcribe.app"
bash -n "$updater"
grep -Fq "$(shasum -a 256 "$zip" | awk '{print $1}')" "$updater"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto -x -k "$zip" "$tmp"
verify_voxcribe "$tmp/VoXcribe.app"
diff -qr "$tmp/VoXcribe.app" "$out/VoXcribe.app"
cd "$tmp"
# Test the same functions used in Update-VoXcribe.command.
rotate() (
  prepare_voxcribe_stage
  ditto "$target" "$stage/VoXcribe.app"
  plutil -replace CFBundleIdentifier -string app.voxcribe.macos "$stage/VoXcribe.app/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$1" "$stage/VoXcribe.app/Contents/Info.plist"
  codesign --force --sign - "$stage/VoXcribe.app"
  install_voxcribe
)
build_number() { plutil -extract CFBundleVersion raw "$1/Contents/Info.plist"; }
current=$(build_number VoXcribe.app)
plutil -replace CFBundleIdentifier -string app.voxcribe.prototype VoXcribe.app/Contents/Info.plist
codesign --force --sign - VoXcribe.app
if verify_voxcribe VoXcribe.app; then exit 1; fi
verify_voxcribe VoXcribe.app installed
rotate "$((current+1))"
verify_voxcribe VoXcribe.app
verify_voxcribe .previous.app.backup installed
rotate "$((current+2))"
rotate "$((current+2))"
[[ "$(build_number .previous.app.backup)" == "$((current+1))" ]]
if bash -eu -c 'source "$1"; prepare_voxcribe_stage; mv "$target" "$stage/active"; exit 1' _ "$OLDPWD/Tools/release.sh"; then exit 1; fi
[[ "$(build_number VoXcribe.app)" == "$((current+2))" ]]
[[ -z "$(find . -name '.stage.*' -print -quit)" ]]
echo "PASS package, checksum, rotation and recovery"
