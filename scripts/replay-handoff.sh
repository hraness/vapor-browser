#!/usr/bin/env bash
# Real, offscreen AppKit/WKWebView journey; run under host-run's mac-ui lane.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export RA_WALK_DIR="${RA_WALK_DIR:-$ROOT_DIR/.ra/handoff-preview}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift test --package-path "$ROOT_DIR" --disable-sandbox --filter VaporBrowserUITests
