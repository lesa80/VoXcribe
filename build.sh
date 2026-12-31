#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Swift Build can stamp the deployment target as the SDK, enabling legacy AppKit controls.
minimum="$(plutil -extract LSMinimumSystemVersion raw Info.plist)"
sdk="$(xcrun --sdk macosx --show-sdk-version)"
bash Tools/build-tinyasr.sh
swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk"
bin="$(swift build -c release --show-bin-path)"
linked_sdk="$(otool -l "$bin/VoXcribe" | awk '$1 == "sdk" { print $2 }')"
if [[ "${linked_sdk%%.*}" != "${sdk%%.*}" ]]; then
  echo "VoXcribe linked SDK $linked_sdk differs from macOS SDK $sdk. Check the linker flags." >&2
  exit 1
fi
# Never include the local signing identity in a distributable ZIP or DMG.
if [[ -z "${VOXCRIBE_DIST:-}" && ( -f "$HOME/Library/Application Support/VoXcribe/LocalSigning/identity" ||
      -f dist/VoXcribe.app/Contents/Resources/LocalSigning.id ) ]]; then
  VOXCRIBE_DIST="$PWD/dist/packages" bash Tools/package.sh "$bin/VoXcribe"
  source Tools/release.sh
  signer="$PWD/Tools/local-sign.sh"
  cd dist
  prepare_voxcribe_stage
  ditto packages/VoXcribe.app "$stage/VoXcribe.app"
  install_voxcribe --enable-local
  echo "Локальная сборка — $target"
else
  bash Tools/package.sh "$bin/VoXcribe"
fi
