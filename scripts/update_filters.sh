#!/usr/bin/env bash
set -euo pipefail

# Explicit opt-in filter list & scriptlet resource updater.
# TraceShield NEVER fetches filter lists or resources in the background at runtime;
# run this script whenever you want fresh rules, scriptlets, and redirect surrogates.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FILTERS_DIR="$ROOT/filters"
SOURCES_DIR="$FILTERS_DIR/sources"
mkdir -p "$SOURCES_DIR"

export PATH="$ROOT/chromium/src/third_party/rust-toolchain/bin:$PATH"

echo "=== Downloading filter lists (uBlock/Standard syntax) ==="

echo "  [1/12] EasyList..."
curl -fsSL "https://easylist.to/easylist/easylist.txt" -o "$SOURCES_DIR/easylist.txt"

echo "  [2/12] EasyPrivacy..."
curl -fsSL "https://easylist.to/easylist/easyprivacy.txt" -o "$SOURCES_DIR/easyprivacy.txt"

echo "  [3/12] Peter Lowe's Ad & Tracking list..."
curl -fsSL "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext" -o "$SOURCES_DIR/peterlowe.txt"

echo "  [4/12] AdGuard Base (uBlock-converted, includes scriptlets & :style)..."
curl -fsSL "https://filters.adtidy.org/extension/ublock/filters/2_optimized.txt" -o "$SOURCES_DIR/adguard_base.txt"

echo "  [5/12] AdGuard Tracking Protection (uBlock-converted)..."
curl -fsSL "https://filters.adtidy.org/extension/ublock/filters/3_optimized.txt" -o "$SOURCES_DIR/adguard_tracking.txt"

echo "  [6/12] AdGuard Annoyances (cookie banners, popups, modals)..."
curl -fsSL "https://filters.adtidy.org/extension/ublock/filters/14_optimized.txt" -o "$SOURCES_DIR/adguard_annoyances.txt"

echo "  [7/12] AdGuard URL Tracking (\$removeparam)..."
curl -fsSL "https://filters.adtidy.org/extension/ublock/filters/17_optimized.txt" -o "$SOURCES_DIR/adguard_url_tracking.txt"

echo "  [8/12] uBlock Origin Filters..."
curl -fsSL "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt" -o "$SOURCES_DIR/ublock_filters.txt"

echo "  [9/12] uBlock Origin Privacy..."
curl -fsSL "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt" -o "$SOURCES_DIR/ublock_privacy.txt"

echo "  [10/12] uBlock Origin Badware..."
curl -fsSL "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt" -o "$SOURCES_DIR/ublock_badware.txt"

echo "  [11/12] uBlock Origin Quick Fixes..."
curl -fsSL "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt" -o "$SOURCES_DIR/ublock_quick_fixes.txt"

echo "  [12/12] uBlock Origin Unbreak..."
curl -fsSL "https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt" -o "$SOURCES_DIR/ublock_unbreak.txt"

touch "$FILTERS_DIR/custom.txt"

{
  echo "! Combined TraceShield Filter Bundle"
  for f in \
    easylist.txt \
    easyprivacy.txt \
    peterlowe.txt \
    adguard_base.txt \
    adguard_tracking.txt \
    adguard_annoyances.txt \
    adguard_url_tracking.txt \
    ublock_filters.txt \
    ublock_privacy.txt \
    ublock_badware.txt \
    ublock_quick_fixes.txt \
    ublock_unbreak.txt; do
    cat "$SOURCES_DIR/$f"
    printf "\n"
  done
  cat "$FILTERS_DIR/custom.txt"
} > "$FILTERS_DIR/filters.txt"

LINES=$(wc -l < "$FILTERS_DIR/filters.txt")
SIZE=$(du -h "$FILTERS_DIR/filters.txt" | awk '{print $1}')
echo "Built $FILTERS_DIR/filters.txt ($LINES lines, $SIZE)"

echo ""
echo "=== Building adblock_rs tools ==="
cargo build --manifest-path "$ROOT/adblock_rs/Cargo.toml" --release --bins

echo ""
echo "=== Compiling filters.dat ==="
"$ROOT/adblock_rs/target/release/compile_filters" \
  "$FILTERS_DIR/filters.txt" \
  "$FILTERS_DIR/filters.dat"

echo ""
echo "=== Assembling scriptlet & surrogate redirect resources ==="
TMPDIR_RES="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_RES"' EXIT

echo "  Downloading uBlock Origin resources (scriptlets + web_accessible_resources)..."
curl -fsSL "https://github.com/gorhill/uBlock/archive/refs/heads/master.tar.gz" \
  -o "$TMPDIR_RES/ublock.tar.gz"
tar -xzf "$TMPDIR_RES/ublock.tar.gz" -C "$TMPDIR_RES"
UBLOCK_ROOT="$TMPDIR_RES/uBlock-master"

echo "  Downloading Brave custom scriptlet resources..."
curl -fsSL "https://raw.githubusercontent.com/brave/adblock-resources/master/dist/resources.json" \
  -o "$TMPDIR_RES/brave_resources.json"

echo "  Extracting uBlock Origin builtin scriptlets via Node..."
node --input-type=module -e "
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
const mod = await import(pathToFileURL(process.argv[1]).href);
const out = mod.builtinScriptlets.map(s => ({
  name: s.name,
  aliases: s.aliases ?? [],
  kind: { mime: s.world === 'ISOLATED' ? 'application/javascript' : (s.name.endsWith('.fn') ? 'fn/javascript' : 'application/javascript') },
  content: Buffer.from(s.fn.toString(), 'utf8').toString('base64'),
  dependencies: s.dependencies ?? [],
}));
fs.writeFileSync(process.argv[2], JSON.stringify(out), 'utf8');
console.log('  Extracted ' + out.length + ' uBO builtin scriptlets');
" "$UBLOCK_ROOT/src/js/resources/scriptlets.js" "$TMPDIR_RES/ubo_scriptlets.json"

"$ROOT/adblock_rs/target/release/assemble_resources" \
  "$UBLOCK_ROOT/src/web_accessible_resources" \
  "$UBLOCK_ROOT/src/js/redirect-resources.js" \
  "$TMPDIR_RES/ubo_scriptlets.json" \
  "$TMPDIR_RES/brave_resources.json" \
  "$FILTERS_DIR/resources.json"

mkdir -p "$ROOT/embedder/prebuilt"
cp "$FILTERS_DIR/filters.dat" \
   "$FILTERS_DIR/filters.dat.meta" \
   "$FILTERS_DIR/resources.json" \
   "$ROOT/embedder/prebuilt/"
echo "Updated embedder/prebuilt/{filters.dat,filters.dat.meta,resources.json}"
