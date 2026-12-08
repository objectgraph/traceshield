#!/usr/bin/env bash
set -euo pipefail

ROOT="/Users/gavi/work/traceshield"
SRC="$ROOT/chromium/src"
OUT_DIR="out/Release"

export PATH="$ROOT/depot_tools:$PATH"

if [ ! -L "$SRC/traceshield" ] && [ ! -e "$SRC/traceshield" ]; then
  ln -s "$ROOT/embedder" "$SRC/traceshield"
fi

mkdir -p "$SRC/$OUT_DIR"
cp "$ROOT/config/args.gn" "$SRC/$OUT_DIR/args.gn"

cd "$SRC"
gn gen "$OUT_DIR" --root-target="//traceshield" --root-pattern="//traceshield:*"
gn check "$OUT_DIR" //traceshield:* --root-target="//traceshield" --root-pattern="//traceshield:*"
