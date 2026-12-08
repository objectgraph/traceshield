#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   bash scripts/update.sh                  # auto-detect latest Chrome Stable for macOS
#   bash scripts/update.sh 159.0.8154.60    # pin to specific Chromium tag

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/chromium/src"

if [ $# -ge 1 ]; then
  TAG="$1"
else
  TAG="$(python3 -c '
import json, urllib.request
url = "https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1"
data = json.loads(urllib.request.urlopen(url, timeout=15).read().decode())
print(data[0]["version"])
')"
  echo "Latest Chrome Stable (Mac): $TAG"
fi

# Update VERSION (reset BUILD_NUMBER to 1 on new Chromium version, else increment)
OLD_VER=""
OLD_BUILD="0"
if [ -f "$ROOT/VERSION" ]; then
  # shellcheck disable=SC1091
  source "$ROOT/VERSION"
  OLD_VER="${CHROMIUM_VERSION:-}"
  OLD_BUILD="${BUILD_NUMBER:-0}"
fi
if [ "$TAG" = "$OLD_VER" ]; then
  NEW_BUILD="$((OLD_BUILD + 1))"
else
  NEW_BUILD="1"
fi
TODAY="$(date -u +%Y-%m-%d)"
cat > "$ROOT/VERSION" <<EOF
CHROMIUM_VERSION=$TAG
BUILD_NUMBER=$NEW_BUILD
BUILD_DATE=$TODAY
EOF
echo "Updated VERSION -> $TAG (build $NEW_BUILD, $TODAY)"

export PATH="$ROOT/depot_tools:$PATH"

cd "$SRC"
git fetch --depth 1 origin "refs/tags/$TAG:refs/tags/$TAG"
git checkout "refs/tags/$TAG"

cd "$ROOT/chromium"
gclient sync --no-history -D

# Refresh adblock filter lists and recompile filters.dat
bash "$ROOT/scripts/update_filters.sh"

# Rebuild TraceShield.app and verify zero-egress / adblock / WebGL invariants
bash "$ROOT/scripts/build.sh"
python3 "$ROOT/scripts/audit_egress.py"
