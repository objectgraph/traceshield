#!/usr/bin/env bash
set -euo pipefail

APP="/Users/gavi/work/traceshield/chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield"
exec "$APP" "$@"
