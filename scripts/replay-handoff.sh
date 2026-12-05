#!/usr/bin/env bash
# Real, offscreen AppKit/WKWebView only; run under host-run's mac-native lane.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export RA_WALK_DIR="${RA_WALK_DIR:-$ROOT_DIR/.ra/handoff-preview}"
swift test --package-path "$ROOT_DIR" --disable-sandbox --filter HandoffLayoutTests
