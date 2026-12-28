#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
binary=${1:-"$PWD/dist/VoXcribe.app/Contents/MacOS/VoXcribe"}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
sed '/^import WhisperKit/d; /^func worker(/,$d' Sources/VoXcribe/Worker.swift > "$d/Message.swift"
swiftc Sources/VoXcribe/{Media,Transcript,ModelPaths,Silero,LiveSpeech}.swift "$d/Message.swift" Tools/LiveTest.swift -o "$d/live-test"
voice=Milena
if say -v '?' | grep -F 'Milena (Russian (Russia))' >/dev/null; then voice='Milena (Russian (Russia))'; fi
say -v "$voice" -r 150 -o "$d/speech.aiff" 'Следующая встреча состоится в пятницу в десять утра.'
afconvert -f WAVE -d LEI16@48000 -c 1 "$d/speech.aiff" "$d/speech.wav"
"$d/live-test" "$binary" "$d"
