#!/bin/bash
set -euo pipefail
source Tools/release.sh
root="$PWD"
out="${VOXCRIBE_DIST:-$PWD/dist}"
mkdir -p "$out"
cd "$out"
prepare_voxcribe_stage
cd "$root"
app="$stage/VoXcribe.app"
r="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$r"
cp "$1" "$app/Contents/MacOS/VoXcribe"
cp Info.plist "$app/Contents/"
cp LICENSE "$r/VoXcribe-LICENSE"
cp Vendor/MarkdownUI/LICENSE "$r/MarkdownUI-LICENSE"
cp .build/checkouts/swift-cmark/COPYING "$r/swift-cmark-LICENSE"
cp Branding/VoXcribe.icns "$r/"
mkdir -p "$app/Contents/Helpers"
swiftc -O -target arm64-apple-macos14.2 Browser/VoXcribeBridge.swift -o "$app/Contents/Helpers/VoXcribeBridge"
# Remove local build paths in debug symbols before signing the packaged copies.
xcrun strip -S "$app/Contents/MacOS/VoXcribe"
xcrun strip -S "$app/Contents/Helpers/VoXcribeBridge"
codesign --force --sign - "$app/Contents/Helpers/VoXcribeBridge"
cp -R Browser/Chrome "$r/VoXcribe Connect"
cp Tools/models.json Tools/local-sign.sh Tools/update.sh "$r/"
cp Tools/{Silero,FluidAudio}-LICENSE "$r/"
cp Tools/Whisper-LICENSE "$r/"
cp .build/checkouts/argmax-oss-swift/LICENSE "$r/WhisperKit-LICENSE"
cp -R .build/checkouts/argmax-oss-swift/NOTICES "$r/"
if find "$app" \( -name '*.mlmodel*' -o -name '*.bin' -o -name 'tokenizer*.json' -o -name 'tokens.json' \) -print -quit | grep -q .; then
  echo "Unexpected model data in release" >&2
  exit 1
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="VoXcribe-$version.zip"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/$name"
python3 Tools/check-privacy.py --archive "$stage/$name"
write_voxcribe_updater Tools/release.sh "$stage/$name" "$stage/Update-VoXcribe.command"
cd "$out"
install_voxcribe
# Retire only the managed archive with the exact digest from the prior updater.
old=""
if [[ -f Update-VoXcribe.command ]]; then
  old=$(tail -1 Update-VoXcribe.command)
fi
mv "$stage/$name" "$name"
mv "$stage/Update-VoXcribe.command" Update-VoXcribe.command
pattern='^update_voxcribe "(VoXcribe-[0-9]+[.][0-9]+[.][0-9]+[.]zip)" "([a-f0-9]{64})"$'
if [[ "$old" =~ $pattern ]]; then
  prior=${BASH_REMATCH[1]}
  expected=${BASH_REMATCH[2]}
  if [[ "$prior" != "$name" && -f "$prior" && ! -L "$prior" ]] &&
    [[ "$(shasum -a 256 "$prior" | awk '{print $1}')" == "$expected" ]]; then
    mv "$prior" "$stage/"
  fi
fi
echo "$target"
echo "$PWD/$name"
