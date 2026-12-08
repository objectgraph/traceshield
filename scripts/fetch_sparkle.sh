#!/usr/bin/env bash
# Fetch and cache Sparkle 2 (Sparkle.framework + generate_appcast/sign_update)
# into third_party/sparkle/ (gitignored).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPARKLE_VERSION="${SPARKLE_VERSION:-2.10.1}"
DEST="$ROOT/third_party/sparkle"

if [[ -d "$DEST/Sparkle.framework" && -x "$DEST/bin/generate_appcast" ]]; then
  echo "Sparkle already cached at $DEST"
  exit 0
fi

mkdir -p "$DEST"

# Reuse local Catalyst Sparkle cache if present on this Mac.
LOCAL_CACHE="$HOME/work/apple/voov-catalyst/dist/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle"
if [[ -d "$LOCAL_CACHE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" && -d "$LOCAL_CACHE/bin" ]]; then
  echo "Copying Sparkle from local cache ($LOCAL_CACHE)..."
  ditto "$LOCAL_CACHE/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$DEST/Sparkle.framework"
  ditto "$LOCAL_CACHE/bin" "$DEST/bin"
  echo "Sparkle ready at $DEST"
  exit 0
fi

# Otherwise download official Sparkle release tarball from GitHub.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/traceshield-sparkle.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
echo "Downloading $URL..."
curl -fL "$URL" -o "$TMP/Sparkle.tar.xz"
tar -xf "$TMP/Sparkle.tar.xz" -C "$TMP"
ditto "$TMP/Sparkle.framework" "$DEST/Sparkle.framework"
ditto "$TMP/bin" "$DEST/bin"
echo "Sparkle ${SPARKLE_VERSION} ready at $DEST"
