#!/bin/bash
# Offline update drill on isolated copies. No privacy dialogs, no recording.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/release.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
installed="$tmp/VoXcribe.app"
source_app="${1:-$PWD/dist/VoXcribe.app}"
verify_voxcribe "$source_app"
ditto "$source_app" "$installed"
pin=$(cat "$installed/Contents/Resources/LocalSigning.id")
[[ "$pin" =~ ^[A-F0-9]{40}$ ]]
original=$(codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated => //p')
[[ -n "$original" && "$original" == *'certificate leaf'* ]]
check_identity() {
  verify_voxcribe "$installed"
  codesign --verify --strict -R="$original" "$installed"
  [[ "$(codesign -d -r- "$installed" 2>&1 | sed -n 's/^designated => //p')" == "$original" ]]
  [[ "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" == "$1" ]]
}
access() {
  # LaunchServices attributes a preflight to the copy being tested, not to Terminal.
  open -n -g -j -W --stdout "$tmp/access-$1" "$installed" --args --check-screen-access
  local result
  result=$(cat "$tmp/access-$1")
  [[ "$result" == granted || "$result" == not-granted ]]
  echo "$result"
}
# Compile the real staging, checksum and swap implementation, with no GUI relaunch.
sed '/^extension Session/,$d' Sources/VoXcribe/GitHubUpdates.swift > "$tmp/Release.swift"
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import CryptoKit
struct Failure: Error { let reason: String; init(_ s: String) { reason = s } }
let args = CommandLine.arguments
let file = URL(fileURLWithPath: args[1])
let app = URL(fileURLWithPath: args[2])
let sha = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
func prepare(_ checksum: String) throws -> AppUpdate {
  let release = GitHubRelease(version: args[4], prerelease: true, zip: nil, dmg: nil, checksum: checksum)
  return try AppUpdate.prepare(archive: file, release: release, app: app, installed: args[3])
}
precondition((try? prepare(String(repeating: "0", count: 64))) == nil)
let ready = try prepare(sha)
try ready.install { _, _ in }
SWIFT
swiftc "$tmp/main.swift" "$tmp/Release.swift" Sources/VoXcribe/AppUpdate.swift -o "$tmp/app-update"
version=$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")
check_identity "$version"
initial=$(access initial)
echo "ScreenCapture preflight before updates: $initial"
for n in 1 2; do
  next="999.0.$n"
  incoming="$tmp/incoming-$n/VoXcribe.app"
  ditto "$source_app" "$incoming"
  rm "$incoming/Contents/Resources/LocalSigning.id"
  plutil -replace CFBundleShortVersionString -string "$next" "$incoming/Contents/Info.plist"
  /usr/bin/codesign -f -s - "$incoming"
  archive="$tmp/$n.zip"
  ditto -c -k --keepParent "$incoming" "$archive"
  if [[ "$n" == 1 ]]; then
    # Missing config must stop before touching the installed app.
    if HOME="$tmp" /bin/bash -p Tools/local-sign.sh "$installed" "$incoming"; then exit 1; fi
    check_identity "$version"
    "$tmp/app-update" "$archive" "$installed" "$version" "$next"
  else
    # Only the manifest and network transfer are mocked. Exercise the Terminal installer.
    (
      sed '/^main "\$@"$/d' Tools/update.sh > "$tmp/functions"
      source "$tmp/functions"
      expected=$(shasum -a 256 < "$archive")
      check_release() { echo "999.0.2 ${expected%% *}"; }
      curl() { cp "$archive" "${!#}"; }
      main --no-open "$tmp/VoXcribe.app"
    )
  fi
  check_identity "$next"
  status=$(access "$n")
  echo "PASS update $n: same signing requirement, ScreenCapture preflight: $status"
  [[ "$initial" == "$status" ]]
done
