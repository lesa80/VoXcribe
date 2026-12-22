#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
cp Tools/models.json "$w/"
swiftc -target arm64-apple-macos14.2 Sources/VoXcribe/{Media,ModelPaths,ModelSetup,ModelDownload}.swift Tools/ModelTest.swift -o "$w/test"
"$w/test"
