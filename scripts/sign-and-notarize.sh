#!/usr/bin/env bash
# Developer ID sign, Apple-notarize, staple, and Gatekeeper-verify TraceShield.app
# (including Chromium Helpers, TraceShield Framework, adblock dylib, and Sparkle 2),
# producing a versioned drag-to-Applications DMG in dist/releases/ for Sparkle
# appcast & binary delta generation.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_APP="${TRACESHIELD_APP_SRC:-$ROOT/chromium/src/out/Release/TraceShield.app}"
DIST_DIR="$ROOT/dist"
RELEASES_DIR="$DIST_DIR/releases"
APP_OUT="$DIST_DIR/TraceShield.app"

IDENTITY="${DEVELOPER_ID_IDENTITY:-Developer ID Application: ObjectGraph LLC (PHKS4YZMLE)}"
APP_ENTITLEMENTS="$ROOT/config/TraceShield.entitlements"
HELPER_ENTITLEMENTS="$ROOT/config/TraceShieldHelper.entitlements"
ASC_KEY="${ASC_API_KEY:-$HOME/work/AWSKeys/AuthKey_BW29UFPHJM.p8}"
ASC_KEY_ID="${ASC_API_KEY_ID:-BW29UFPHJM}"
ASC_ISSUER="${ASC_API_ISSUER:-69a6de6e-437f-47e3-e053-5b8c7c11a4d1}"

if [[ ! -d "$SRC_APP" ]]; then
  echo "ERROR: $SRC_APP not found. Run ./scripts/build.sh first." >&2
  exit 1
fi
if [[ ! -f "$ASC_KEY" ]]; then
  echo "ERROR: App Store Connect API key not found at $ASC_KEY" >&2
  exit 1
fi

# Enforce fresh AdGuard/uBlock/EasyList filter bundle (<24h old) on every
# shipping release unless explicitly bypassed with ALLOW_STALE_FILTERS=1.
FILTERS_DAT="$ROOT/embedder/prebuilt/filters.dat"
if [[ "${ALLOW_STALE_FILTERS:-0}" != "1" ]]; then
  if [[ ! -f "$FILTERS_DAT" ]]; then
    echo "ERROR: $FILTERS_DAT missing. Run ./scripts/update_filters.sh and ./scripts/build.sh first." >&2
    exit 1
  fi
  FILTERS_MTIME="$(stat -f%m "$FILTERS_DAT")"
  NOW_EPOCH="$(date -u +%s)"
  AGE_HOURS="$(( (NOW_EPOCH - FILTERS_MTIME) / 3600 ))"
  if (( NOW_EPOCH - FILTERS_MTIME > 86400 )); then
    echo "ERROR: $FILTERS_DAT is ${AGE_HOURS}h old (>24h). Run ./scripts/update_filters.sh and ./scripts/build.sh before signing a release (or pass ALLOW_STALE_FILTERS=1)." >&2
    exit 1
  fi
fi

# Ensure Sparkle.framework is bundled
if [[ ! -d "$SRC_APP/Contents/Frameworks/Sparkle.framework" ]]; then
  bash "$ROOT/scripts/fetch_sparkle.sh"
  mkdir -p "$SRC_APP/Contents/Frameworks"
  ditto "$ROOT/third_party/sparkle/Sparkle.framework" \
        "$SRC_APP/Contents/Frameworks/Sparkle.framework"
fi

# Quit any running instance before mutating dist/TraceShield.app
osascript -e 'tell application "TraceShield" to quit' 2>/dev/null || true
sleep 1

mkdir -p "$DIST_DIR" "$RELEASES_DIR"
rm -rf "$APP_OUT"
ditto "$SRC_APP" "$APP_OUT"
find "$APP_OUT" -name ".DS_Store" -delete 2>/dev/null || true

INFO_PLIST="$APP_OUT/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
BUNDLE_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")"
DMG_NAME="TraceShield-${BUNDLE_VER}-arm64.dmg"
DMG_OUT="$RELEASES_DIR/$DMG_NAME"

echo "==> Signing TraceShield ${VERSION} (CFBundleVersion ${BUNDLE_VER})..."
echo "==> [1/6] Stripping extended attributes..."
xattr -cr "$APP_OUT"

echo "==> [2/6] Signing nested libraries, helpers, TraceShield Framework & Sparkle..."
TS_FW="$APP_OUT/Contents/Frameworks/TraceShield Framework.framework"
TS_VER="$TS_FW/Versions/C"

# 2a. Sign dylibs inside TraceShield Framework/Libraries/
if [[ -d "$TS_VER/Libraries" ]]; then
  for lib in "$TS_VER/Libraries"/*.dylib; do
    [[ -f "$lib" ]] || continue
    echo "  signing $(basename "$lib")..."
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
  done
fi

# 2b. Sign Chromium Helper apps inside TraceShield Framework/Helpers/
if [[ -d "$TS_VER/Helpers" ]]; then
  for helper_app in "$TS_VER/Helpers"/*.app; do
    [[ -d "$helper_app" ]] || continue
    echo "  signing $(basename "$helper_app")..."
    codesign --force --options runtime --timestamp \
      --entitlements "$HELPER_ENTITLEMENTS" \
      --sign "$IDENTITY" \
      "$helper_app"
  done
fi

# 2c. Sign TraceShield Framework itself
echo "  signing TraceShield Framework.framework..."
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$TS_FW"

# 2d. Sign Sparkle.framework in strict bottom-up order for Apple Notarization
SPARKLE_FW="$APP_OUT/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE_FW" ]]; then
  echo "  signing Sparkle.framework..."
  SPARKLE_VER="$SPARKLE_FW/Versions/B"
  for xpc in "$SPARKLE_VER/XPCServices/Installer.xpc" "$SPARKLE_VER/XPCServices/Downloader.xpc"; do
    if [[ -d "$xpc" ]]; then
      codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$IDENTITY" "$xpc"
    fi
  done
  if [[ -f "$SPARKLE_VER/Autoupdate" ]]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_VER/Autoupdate"
  fi
  if [[ -d "$SPARKLE_VER/Updater.app" ]]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_VER/Updater.app"
  fi
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_FW"
fi

echo "==> [3/6] Signing main TraceShield.app bundle..."
codesign --force --options runtime --timestamp \
  --entitlements "$APP_ENTITLEMENTS" \
  --sign "$IDENTITY" \
  "$APP_OUT"

echo "==> Verifying strict signature on TraceShield.app..."
codesign --verify --deep --strict --verbose=2 "$APP_OUT"

echo "==> Verifying signed Hardened Runtime binary launches & passes egress audit..."
python3 "$ROOT/scripts/audit_egress.py" --app "$APP_OUT/Contents/MacOS/TraceShield" --idle-seconds 5

echo "==> [4/6] Building drag-to-Applications DMG ($DMG_OUT)..."
TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/traceshield-sign.XXXXXX")"
trap 'rm -rf "$TMP_WORK"' EXIT
DMG_STAGE="$TMP_WORK/dmg-stage"
mkdir -p "$DMG_STAGE"
ditto "$APP_OUT" "$DMG_STAGE/TraceShield.app"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$DMG_OUT"
hdiutil create \
  -volname "TraceShield" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_OUT" >/dev/null

codesign --force --timestamp --sign "$IDENTITY" "$DMG_OUT"
codesign --verify --verbose=2 "$DMG_OUT"

echo "==> [5/6] Submitting DMG to Apple Notary Service..."
SUBMIT_JSON="$TMP_WORK/notary-submit.json"
set +e
xcrun notarytool submit "$DMG_OUT" \
  --key "$ASC_KEY" \
  --key-id "$ASC_KEY_ID" \
  --issuer "$ASC_ISSUER" \
  --wait \
  --output-format json > "$SUBMIT_JSON" 2>&1
NOTARY_RC=$?
set -e
cat "$SUBMIT_JSON"

SUB_ID="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("id",""))' "$SUBMIT_JSON" 2>/dev/null || true)"
STATUS="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("status",""))' "$SUBMIT_JSON" 2>/dev/null || true)"
if [[ "$NOTARY_RC" != "0" || "$STATUS" != "Accepted" ]]; then
  echo "ERROR: Notarization failed (rc=$NOTARY_RC status=$STATUS)." >&2
  if [[ -n "$SUB_ID" ]]; then
    xcrun notarytool log "$SUB_ID" \
      --key "$ASC_KEY" \
      --key-id "$ASC_KEY_ID" \
      --issuer "$ASC_ISSUER" >&2 || true
  fi
  exit 1
fi

echo "==> [6/6] Stapling notarization ticket & verifying Gatekeeper..."
xcrun stapler staple "$DMG_OUT"
xcrun stapler staple "$APP_OUT"
xcrun stapler validate "$DMG_OUT"
xcrun stapler validate "$APP_OUT"

spctl --assess --type execute -vv "$APP_OUT"
spctl --assess --type open --context context:primary-signature -vv "$DMG_OUT"

DMG_BYTES=$(stat -f%z "$DMG_OUT")
DMG_MB=$(awk "BEGIN {printf \"%.1f\", $DMG_BYTES / 1048576}")
SHA256=$(shasum -a 256 "$DMG_OUT" | awk '{print $1}')
echo ""
echo "================ SIGNED & NOTARIZED DMG READY ================"
echo "Version: $VERSION (CFBundleVersion $BUNDLE_VER)"
echo "DMG:     $DMG_OUT ($DMG_MB MB)"
echo "SHA256:  $SHA256"
echo "Next:    ./scripts/publish-release.sh"
echo "=============================================================="
