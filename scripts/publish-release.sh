#!/usr/bin/env bash
# Generate Sparkle 2 appcast.xml + binary .delta patches from dist/releases/
# and upload the release DMG, deltas, and appcast.xml to Cloudflare R2
# (https://static.objectgraph.com/downloads/traceshield/).
#
# Usage:
#   ./scripts/publish-release.sh              # generate appcast + deltas & upload to R2
#   ./scripts/publish-release.sh --dry-run    # generate appcast + deltas locally only
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT/dist"
RELEASES_DIR="$DIST_DIR/releases"
NOTES_DIR="$ROOT/release-notes"
SPARKLE_KEY="${SPARKLE_ED_KEY_FILE:-$HOME/work/AWSKeys/sparkle_traceshield_ed25519.key}"
DOWNLOAD_PREFIX="${TRACESHIELD_DOWNLOAD_PREFIX:-https://static.objectgraph.com/downloads/traceshield/}"
R2_DEST="${TRACESHIELD_R2_DEST:-static:ogblog/downloads/traceshield}"
MAX_DELTAS="${TRACESHIELD_MAX_DELTAS:-5}"

DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [[ ! -d "$RELEASES_DIR" ]] || [[ -z "$(find "$RELEASES_DIR" -maxdepth 1 -name '*.dmg' -print -quit)" ]]; then
  echo "ERROR: No .dmg files found in $RELEASES_DIR. Run ./scripts/sign-and-notarize.sh first." >&2
  exit 1
fi
if [[ ! -f "$SPARKLE_KEY" ]]; then
  echo "ERROR: Sparkle EdDSA private key not found at $SPARKLE_KEY" >&2
  exit 1
fi

# Locate Sparkle's generate_appcast tool
GEN_APPCAST=""
for candidate in \
  "$ROOT/third_party/sparkle/bin/generate_appcast" \
  "$HOME/work/apple/voov-catalyst/dist/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"; do
  if [[ -x "$candidate" ]]; then
    GEN_APPCAST="$candidate"
    break
  fi
done
if [[ -z "$GEN_APPCAST" ]]; then
  bash "$ROOT/scripts/fetch_sparkle.sh"
  GEN_APPCAST="$ROOT/third_party/sparkle/bin/generate_appcast"
fi

# Sync optional release-notes (*.html / *.md) beside their DMG
if [[ -d "$NOTES_DIR" ]]; then
  for note in "$NOTES_DIR"/*.html "$NOTES_DIR"/*.md; do
    [[ -f "$note" ]] && cp "$note" "$RELEASES_DIR/"
  done
fi

echo "==> [1/3] Generating Sparkle appcast.xml and binary .delta patches..."
"$GEN_APPCAST" \
  --ed-key-file "$SPARKLE_KEY" \
  --download-url-prefix "$DOWNLOAD_PREFIX" \
  --maximum-deltas "$MAX_DELTAS" \
  --embed-release-notes \
  "$RELEASES_DIR"

echo "==> Generated files in $RELEASES_DIR:"
ls -lh "$RELEASES_DIR"/*.dmg "$RELEASES_DIR"/*.delta "$RELEASES_DIR/appcast.xml" 2>/dev/null || true

if [[ "$DRY_RUN" == "1" ]]; then
  echo ""
  echo "==> [DRY RUN] Skipping R2 upload. Generated appcast.xml preview:"
  cat "$RELEASES_DIR/appcast.xml"
  exit 0
fi

RCLONE_BIN="$(command -v rclone || echo /opt/homebrew/bin/rclone)"
if [[ ! -x "$RCLONE_BIN" ]]; then
  echo "ERROR: rclone not found (install via 'brew install rclone' and configure the 'static:' remote)." >&2
  exit 1
fi

echo "==> [2/3] Uploading versioned DMGs and binary .delta patches to R2..."
LATEST_DMG="$(ls -t "$RELEASES_DIR"/*.dmg | head -1)"
LATEST_NAME="$(basename "$LATEST_DMG")"

for f in "$RELEASES_DIR"/*.dmg "$RELEASES_DIR"/*.delta; do
  [[ -f "$f" ]] || continue
  base="$(basename "$f")"
  echo "  -> $base ($(du -h "$f" | awk '{print $1}'))"
  "$RCLONE_BIN" copyto --s3-no-check-bucket --s3-chunk-size 64M --s3-upload-concurrency 4 \
    "$f" "$R2_DEST/$base"
done

echo "  -> TraceShield-latest-arm64.dmg (fresh-install alias of $LATEST_NAME)"
"$RCLONE_BIN" copyto --s3-no-check-bucket --s3-chunk-size 64M --s3-upload-concurrency 4 \
  "$LATEST_DMG" "$R2_DEST/TraceShield-latest-arm64.dmg"

echo "  -> appcast.xml (Cache-Control: no-cache, max-age=0, must-revalidate)"
"$RCLONE_BIN" copyto --s3-no-check-bucket \
  --header-upload "Cache-Control: no-cache, max-age=0, must-revalidate" \
  --header-upload "Content-Type: application/xml; charset=utf-8" \
  "$RELEASES_DIR/appcast.xml" "$R2_DEST/appcast.xml"

echo "==> [3/3] Verifying live public URLs..."
curl -sI "${DOWNLOAD_PREFIX}appcast.xml" | head -10
curl -sI "${DOWNLOAD_PREFIX}${LATEST_NAME}" | head -10

echo ""
echo "================ PUBLISHED TO CLOUDFLARE R2 ================"
echo "Appcast:     ${DOWNLOAD_PREFIX}appcast.xml"
echo "Versioned:   ${DOWNLOAD_PREFIX}${LATEST_NAME}"
echo "Latest link: ${DOWNLOAD_PREFIX}TraceShield-latest-arm64.dmg"
echo "============================================================"
