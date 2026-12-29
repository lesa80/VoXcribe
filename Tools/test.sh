#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
echo "$w"
swiftc Sources/VoXcribe/{SettingsMigration,Media,MediaImport,Transcript,TranscriptDocument,TranscriptExport,LanguageAPI,LanguageLibrary,LanguagePlan,LanguageRun,LanguageDraft,ModelPaths,Recorder,RecordingFolder,Waveform,Writer,GigaAM,Silero,SpeechGate,AutoRecording,AppFilter,Merge,RecordingTrash,VideoSource,ScreenMovie,ScreenEncoder,MovieProject,MovieComposition,MovieCaptions,MovieHeading,MovieOverlay,MovieExport,TrackEditing,WorkspaceLayout}.swift Tools/AudioTest.swift Tools/LanguageTest.swift Tools/TranscriptTest.swift Tools/EditingTest.swift Tools/MeetingTest.swift Tools/MovieTest.swift -o "$w/audio-test"
"$w/audio-test" "$w" --configure
"$w/audio-test" "$w"
if [[ "${1:-}" == --synthetic ]]; then
  echo "Проверки аудио и текста на синтетических данных пройдены."
  exit 0
fi
voice=Milena
if say -v '?' | grep -F 'Milena (Russian (Russia))' >/dev/null; then voice='Milena (Russian (Russia))'; fi
say -v "$voice" -r 155 -o "$w/test.aiff" 'Сегодня мы проверяем распознавание русской речи. Следующая встреча состоится в пятницу в десять часов утра.'
bin="${VOXCRIBE_DIST:-$PWD/dist}/VoXcribe.app/Contents/MacOS/VoXcribe"
root="$HOME/Library/Application Support/VoXcribe/Models"
models=()
for pair in giga:GigaAM whisper:WhisperTurbo whisper-large-v3:WhisperLargeV3; do
  if [[ -d "$root/${pair#*:}" ]]; then
    models+=("${pair%%:*}")
  else
    echo "Модель не установлена — ${pair#*:}"
  fi
done
if (( ${#models[@]} )); then
for model in "${models[@]}"; do
    "$bin" --asr "$w/test.aiff" 0 "$model" ru > "$w/$model.log" || { cat "$w/$model.log"; exit 2; }
    grep -q '"done":true' "$w/$model.log"
    grep -i 'пятниц' "$w/$model.log"
done
fi
if "$bin" --asr "$w/test.aiff" 0 unknown ru > "$w/unknown"; then exit 1; fi
grep -q '"error"' "$w/unknown"
if "$bin" --asr "$w/missing.aiff" 0 giga ru > "$w/error"; then exit 1; fi
grep -q '"error"' "$w/error"
echo "Проверки аудио и текста пройдены."
