#!/bin/bash
# Derive both release assets from the same checked ZIP.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/release.sh
name="VoXcribe-$(plutil -extract CFBundleShortVersionString raw Info.plist)"
out="${VOXCRIBE_DIST:-$PWD/dist}"
if [[ -z "${VOXCRIBE_DIST:-}" && -f "$out/VoXcribe.app/Contents/Resources/LocalSigning.id" ]]; then
  out="$out/packages"
fi
[[ ! -e "$out/VoXcribe.app/Contents/Resources/LocalSigning.id" ]] || exit 1
python3 Tools/check-privacy.py --archive "$out/$name.zip"
cd "$out"
tmp=$(mktemp -d "$PWD/.image.XXXXXX")
cleanup_image() {
  if [[ -d "$tmp/volume/VoXcribe.app" ]]; then
    hdiutil detach -quiet "$tmp/volume" || return 1
  fi
  rm -rf "$tmp"
}
trap cleanup_image EXIT
mkdir "$tmp/source" "$tmp/volume"
ditto -x -k "$name.zip" "$tmp/source"
verify_voxcribe "$tmp/source/VoXcribe.app"
diff -qr VoXcribe.app "$tmp/source/VoXcribe.app"
[[ "$(ls -A "$tmp/source")" == VoXcribe.app ]]
ln -s /Applications "$tmp/source/Applications"
hdiutil create -quiet -volname VoXcribe -fs HFS+ -format UDZO -srcfolder "$tmp/source" "$tmp/$name.dmg"
hdiutil verify -quiet "$tmp/$name.dmg"
hdiutil attach -readonly -nobrowse -quiet -mountpoint "$tmp/volume" "$tmp/$name.dmg"
verify_voxcribe "$tmp/volume/VoXcribe.app"
diff -qr VoXcribe.app "$tmp/volume/VoXcribe.app"
[[ "$(readlink "$tmp/volume/Applications")" == /Applications ]]
hdiutil detach -quiet "$tmp/volume"
mv "$tmp/$name.dmg" "$name.dmg"
shasum -a 256 "$name.zip" "$name.dmg" > "$tmp/SHA256SUMS"
mv "$tmp/SHA256SUMS" SHA256SUMS
shasum -a 256 -c SHA256SUMS
