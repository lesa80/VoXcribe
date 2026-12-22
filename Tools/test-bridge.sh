#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
app=
cleanup() {
  if [[ -n "${app:-}" ]]; then
    kill "$app" 2>/dev/null || true
    wait "$app" 2>/dev/null || true
  fi
  rm -rf "$d"
}
trap cleanup EXIT
echo "$d"
bundle="$d/ConnectFixture.app/Contents"
mkdir -p "$bundle/Resources" "$bundle/Helpers" "$bundle/MacOS" "$d/src"
cp -R Browser/Chrome "$bundle/Resources/VoXcribe Connect"
cp Info.plist "$bundle/Info.plist"
plutil -replace CFBundleIdentifier -string "app.voxcribe.test.$(basename "$d")" "$bundle/Info.plist"
plutil -replace CFBundleExecutable -string "Fixture" "$bundle/Info.plist"
cp Sources/VoXcribe/*.swift "$d/src/"
mv "$d/src/Entry.swift" "$d/Entry.txt"
sed '/^import WhisperKit/d; /^func worker(/,$d' Sources/VoXcribe/Worker.swift > "$d/src/Worker.swift"
cp Browser/VoXcribeBridge.swift "$d/host.swift"

sed -i '' "s|URL.applicationSupportDirectory|URL(fileURLWithPath:\"$d\")|g;s|VoXcribe/Connect|Connect|g;s|Google/Chrome/NativeMessagingHosts|NativeMessagingHosts|g" "$d/src/ConnectInstaller.swift" "$d/host.swift" "$d/src/Recorder.swift" "$d/src/Recordings.swift"
# The fixture simulates speech monitoring without activating either hardware input.
sed -i '' '/^  func enable(_ i: Int) throws {/,/^  }$/c\
  func enable(_ i: Int) throws { enabledAt[i] = ProcessInfo.processInfo.systemUptime }
' "$d/src/Session.swift"
grep -q 'func enable(_ i: Int) throws { enabledAt' "$d/src/Session.swift"
swiftc -target arm64-apple-macos14.2 "$d/host.swift" -o "$bundle/Helpers/VoXcribeBridge"
swiftc -target arm64-apple-macos14.2 "$d/src/"*.swift Tools/ConnectIntegration.swift -o "$bundle/MacOS/Fixture"
"$bundle/MacOS/Fixture" "$d" &
app=$!
for _ in {1..50}; do if [ -f "$d/Connect/endpoint" ]; then break; fi; sleep 0.1; done
VX_FIXTURE="$d" node Tools/test-connect.cjs
wait "$app"
app=
