#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
echo "$w"
swiftc Sources/VoXcribe/{Media,ModelPaths,Recorder,RecordingFolder,Writer,GigaAM,Silero,SpeechGate,AutoRecording,AppFilter,Merge,VideoSource,RecordingTrash}.swift Tools/AutoTest.swift -o "$w/auto-test"
voice=Milena
if say -v '?' | grep -F 'Milena (Russian (Russia))' >/dev/null; then voice='Milena (Russian (Russia))'; fi
say -v "$voice" -r 155 -o "$w/speech.aiff" 'Добрый день, коллеги. Сегодня мы проверяем запись русской речи.'
"$w/auto-test" "$w" "$HOME/Library/Application Support/VoXcribe/Models/GigaAM"
