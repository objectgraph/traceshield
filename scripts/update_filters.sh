#!/usr/bin/env bash
set -euo pipefail

# Explicit opt-in filter list updater.
# TraceShield NEVER fetches filter lists in the background at runtime;
# run this script whenever you want fresh EasyList / EasyPrivacy / AdGuard rules.

ROOT="/Users/gavi/work/traceshield"
FILTERS_DIR="$ROOT/filters"
mkdir -p "$FILTERS_DIR/sources"

echo "Downloading EasyList..."
curl -fsSL "https://easylist.to/easylist/easylist.txt" -o "$FILTERS_DIR/sources/easylist.txt"

echo "Downloading EasyPrivacy..."
curl -fsSL "https://easylist.to/easylist/easyprivacy.txt" -o "$FILTERS_DIR/sources/easyprivacy.txt"

echo "Downloading Peter Lowe's Ad & Tracking list..."
curl -fsSL "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext" -o "$FILTERS_DIR/sources/peterlowe.txt"

echo "Downloading AdGuard Base (optimized)..."
curl -fsSL "https://filters.adtidy.org/extension/chromium/filters/2_optimized.txt" -o "$FILTERS_DIR/sources/adguard_base.txt"

echo "Downloading AdGuard Tracking Protection (optimized)..."
curl -fsSL "https://filters.adtidy.org/extension/chromium/filters/3_optimized.txt" -o "$FILTERS_DIR/sources/adguard_tracking.txt"

touch "$FILTERS_DIR/custom.txt"

{
  echo "! Combined CleanEngine Filter Bundle"
  cat "$FILTERS_DIR/sources/easylist.txt"
  printf "\n"
  cat "$FILTERS_DIR/sources/easyprivacy.txt"
  printf "\n"
  cat "$FILTERS_DIR/sources/peterlowe.txt"
  printf "\n"
  cat "$FILTERS_DIR/sources/adguard_base.txt"
  printf "\n"
  cat "$FILTERS_DIR/sources/adguard_tracking.txt"
  printf "\n"
  cat "$FILTERS_DIR/custom.txt"
} > "$FILTERS_DIR/filters.txt"

LINES=$(wc -l < "$FILTERS_DIR/filters.txt")
SIZE=$(du -h "$FILTERS_DIR/filters.txt" | awk '{print $1}')
echo "Built $FILTERS_DIR/filters.txt ($LINES lines, $SIZE)"

COMPILER="$ROOT/adblock_rs/target/release/compile_filters"
if [ -x "$COMPILER" ]; then
  "$COMPILER" "$FILTERS_DIR/filters.txt" "$FILTERS_DIR/filters.dat"
  mkdir -p "$ROOT/embedder/prebuilt"
  cp "$FILTERS_DIR/filters.dat" "$FILTERS_DIR/filters.dat.meta" "$ROOT/embedder/prebuilt/"
fi
