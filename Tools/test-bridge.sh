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
if [[ "${VX_TEST_TAB:-}" == 1 ]]; then
  # Simulate a background document that predates an hour of system sleep.
  echo "Object.defineProperty(performance,'timeOrigin',{value:performance.timeOrigin-3600000})" >> "$bundle/Resources/VoXcribe Connect/offscreen.js"
fi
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
# Feed only the fixture's segment queue, without opening an audio device.
cat >> "$d/src/Recorder.swift" <<'SWIFT'

extension Recorder {
  func injectTestAudio() throws {
    try queue.sync {
      try segments?.receive(id: 1, data: Data(count: 24000), time: 0, rms: 0)
    }
  }
}
SWIFT
swiftc -target arm64-apple-macos14.2 "$d/host.swift" -o "$bundle/Helpers/VoXcribeBridge"
# A private, inert bundle for testing replacement without launching a second app.
demo="$d/VoXcribe.app"
mkdir -p "$demo/Contents/MacOS"
cp "$bundle/Helpers/VoXcribeBridge" "$demo/Contents/MacOS/VoXcribe"
cp Info.plist "$demo/Contents/"
plutil -replace CFBundleShortVersionString -string 0.20.0 "$demo/Contents/Info.plist"
codesign --force --sign - "$demo"
ditto -c -k --keepParent "$demo" "$d/update.zip"
plutil -replace CFBundleShortVersionString -string 0.19.0 "$demo/Contents/Info.plist"
codesign --force --sign - "$demo"
# Build the fixture with the real document renderer. SwiftPM resolves its C modules
# on both Xcode and standalone Command Line Tools, whose object layouts differ.
if [[ ! -d .build/checkouts/swift-cmark ]]; then swift package resolve; fi
cp -R Vendor/MarkdownUI "$d/MarkdownUI"
cp Tools/ConnectIntegration.swift "$d/src/"
cat > "$d/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(
  name: "ConnectFixture", platforms: [.macOS("14.2")],
  dependencies: [.package(path: "swift-cmark")],
  targets: [
    .target(name: "MarkdownUI", dependencies: [
      .product(name: "cmark-gfm", package: "swift-cmark"),
      .product(name: "cmark-gfm-extensions", package: "swift-cmark")
    ], path: "MarkdownUI", exclude: ["LICENSE", "README.md"]),
    .executableTarget(name: "Fixture", dependencies: ["MarkdownUI"], path: "src")
  ])
SWIFT
ln -s "$PWD/.build/checkouts/swift-cmark" "$d/swift-cmark"
swift build --package-path "$d" --product Fixture
cp "$(swift build --package-path "$d" --show-bin-path)/Fixture" "$bundle/MacOS/Fixture"
"$bundle/MacOS/Fixture" "$d" &
app=$!
# Let the in-process room scenarios finish before Chromium starts posting its own roster.
for _ in {1..200}; do
  if [[ -f "$d/browser-ready" ]]; then break; fi
  kill -0 "$app" 2>/dev/null || exit 1
  sleep 0.1
done
test -f "$d/browser-ready"
VX_FIXTURE="$d" node Tools/test-connect.cjs
wait "$app"
app=
