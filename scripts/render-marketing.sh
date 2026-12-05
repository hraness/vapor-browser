#!/usr/bin/env bash
# Regenerate docs/images from the shipping handoff UI (offscreen AppKit + WKWebView, synthetic page).
# Run under host-run's mac-ui lane:
#   host-run --mode=heavy --lane=mac-ui --label=vapor-browser-screens -- bash scripts/render-marketing.sh
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/docs/images}"
swift build --package-path "$ROOT_DIR" --disable-sandbox --product vapor-browser -Xswiftc -warnings-as-errors
BIN_PATH="$(swift build --package-path "$ROOT_DIR" --show-bin-path)"
"$BIN_PATH/vapor-browser" render-marketing "$OUT_DIR"
