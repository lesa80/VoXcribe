#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
r="$PWD/dist/VoXcribe.app/Contents/Resources"
models="$HOME/Library/Application Support/VoXcribe/Models"
[[ -d "$models/VAD" && -d "$models/GigaAM" ]] || { echo 'Сначала установите Silero VAD и GigaAM в настройках'; exit 1; }
cache="$HOME/Library/Caches/VoXcribe/Developer.noindex"
mkdir -p "$cache"
app="$cache/VoXcribe Signal Test.app"
if [ ! -d "$app" ] || [ Sources/VoXcribe/ModelPaths.swift -nt "$app" ]; then
  stage=$(mktemp -d "$cache/test.XXXXXX")
  tmp="$stage/VoXcribe Signal Test.app"
  mkdir -p "$tmp/Contents/"{Resources,MacOS}
  cp Info.plist "$tmp/Contents/"
  p="$tmp/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string app.voxcribe.signalcomparison "$p"
  plutil -replace CFBundleExecutable -string MicCheck "$p"
  plutil -replace CFBundleName -string "VoXcribe Signal Test" "$p"
  plutil -replace CFBundleDisplayName -string "VoXcribe Signal Test" "$p"
  plutil -replace NSMicrophoneUsageDescription -string 'Нажмите «Разрешить», чтобы начать проверку на 72 секунды. Первые 12 секунд не говорите, затем следуйте подсказкам. Звук будет удалён после проверки.' "$p"
  plutil -remove NSAudioCaptureUsageDescription "$p"
  cp -R "$r"/{VoXcribe.icns,Silero-LICENSE,FluidAudio-LICENSE} "$tmp/Contents/Resources/"
  swiftc -O -D MICROPHONE_TEST -swift-version 5 -target arm64-apple-macos26.0 Sources/VoXcribe/{Media,ModelPaths,Recorder,RecordingFolder,Writer,GigaAM,Silero,SpeechGate,AutoRecording,AppFilter,Merge,VideoSource,RecordingTrash}.swift Tools/MicCheck/*.swift -o "$tmp/Contents/MacOS/MicCheck"
  codesign --force --sign - "$tmp"
  codesign --verify --strict "$tmp"
  if [ -d "$app" ]; then mv "$app" "$stage/Previous.app.backup"; fi
  mv "$tmp" "$app"
  rmdir "$stage" 2>/dev/null || true
fi
if [ "${1:-}" = '--build' ]; then exit 0;fi
if [ "${1:-}" = '--fixture' ];then
  sample="$(mktemp -d)/voice.aiff"
  say -v Milena -r 155 -o "$sample" 'Сегодня мы проверяем распознавание русской речи. Следующая встреча состоится в пятницу в десять часов утра.'
  "$app/Contents/MacOS/MicCheck" --fixture "$sample"
else
  open -W --stdout "$PWD/dist/microphone.log" --stderr "$PWD/dist/microphone.err" "$app"
fi
