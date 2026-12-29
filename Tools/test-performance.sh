#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
swiftc -O -target arm64-apple-macos14.2 Sources/VoXcribe/{Media,Transcript,TranscriptDocument,ModelPaths,Recorder,RecordingFolder,Writer,GigaAM,Silero,SpeechGate,AutoRecording,AppFilter,RecordingTrash,TrackEditing}.swift Tools/PerformanceTest.swift -o "$w/test"
"$w/test" "$w"
