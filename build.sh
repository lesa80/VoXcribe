#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# Swift Build can stamp the deployment target as the SDK, enabling legacy AppKit controls.
minimum="$(plutil -extract LSMinimumSystemVersion raw Info.plist)"
sdk="$(xcrun --sdk macosx --show-sdk-version)"
swift build -c release -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk"
bin="$(swift build -c release --show-bin-path)"
linked_sdk="$(otool -l "$bin/VoXcribe" | awk '$1 == "sdk" { print $2 }')"
if [[ "${linked_sdk%%.*}" != "${sdk%%.*}" ]]; then
  echo "VoXcribe linked SDK $linked_sdk differs from macOS SDK $sdk. Check the linker flags." >&2
  exit 1
fi
bash Tools/package.sh "$bin/VoXcribe"
