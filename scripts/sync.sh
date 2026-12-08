#!/usr/bin/env bash
set -euo pipefail

export PATH="/Users/gavi/work/traceshield/depot_tools:$PATH"
cd /Users/gavi/work/traceshield/chromium
gclient sync --no-history -D -j16
