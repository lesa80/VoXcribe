#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Fetch just the engine. Weights are installed from the app's signed catalog.
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
src="$PWD/.build/tinyasr"
if ! command -v cargo >/dev/null; then
  echo "TinyASR requires Rust with Cargo (edition 2024)." >&2
  exit 1
fi
if [[ ! -d "$src/.git" ]]; then
  git init -q "$src"
  git -C "$src" remote add origin https://github.com/dkaraush/tinyasr.git
fi
if [[ "$(git -C "$src" rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]]; then
  git -C "$src" sparse-checkout set src include
  git -C "$src" fetch --depth=1 --filter=blob:none origin "$revision"
  git -C "$src" checkout --detach "$revision"
fi
git -C "$src" diff --exit-code "$revision" -- Cargo.toml include src
cargo build --offline --manifest-path "$src/Cargo.toml" --target-dir "$src/target" --release --features c-api --lib
echo 'module CTinyASR { header "tinyasr.h" export * }' > "$src/include/module.modulemap"
