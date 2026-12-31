#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
node -e 'require("playwright-core")' || {
  echo "Для теста Chrome установите playwright-core и Chromium по инструкции в Docs/Development.md."
  exit 1
}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export VOXCRIBE_DIST="$scratch/dist"
bash build.sh
bash Tools/test-package.sh
bash Tools/test-update.sh
bash Tools/test.sh
bash Tools/test-models.sh
models="$HOME/Library/Application Support/VoXcribe/Models"
if [[ -d "$models/GigaAM" && -d "$models/VAD" ]]; then
  bash Tools/test-auto.sh
  bash Tools/test-live.sh "$VOXCRIBE_DIST/VoXcribe.app/Contents/MacOS/VoXcribe"
else
  echo "Пропущена проверка автозаписи. Нужны GigaAM-v4 и Silero VAD."
fi
python3 Tools/test-worker.py
bash Tools/test-performance.sh
bash Tools/test-bridge.sh
VX_TEST_TAB=1 bash Tools/test-bridge.sh
echo "Проверки установленных компонентов пройдены."
