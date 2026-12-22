#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Tools"
cp Tools/check-privacy.py "$tmp/Tools/"
cp .gitignore "$tmp/"
cd "$tmp"
unset GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git init -q
git config user.name "Test"
git config user.email test@example.invalid
reject() {
  if python3 Tools/check-privacy.py "$@" >out 2>&1; then
    echo "Ожидался отказ проверки" >&2
    exit 1
  fi
  grep -q 'Требуют проверки' out
}
echo "Пример" > example.md
git add example.md
git commit --quiet -m Initial
python3 Tools/check-privacy.py --history
git check-ignore -q meeting.TxT
git mv example.md meeting.TxT
reject
git commit --quiet -m Rename
git mv meeting.TxT example.md
git commit --quiet -m Restore
reject --history
git config user.email test@host.local
reject --identity
git commit --quiet --allow-empty -m Identity
git config user.email test@example.invalid
reject --history
grep -q 'Локальная почта' out
echo "PASS privacy, renamed files, identities and history"
