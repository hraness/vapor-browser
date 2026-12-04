#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BINARY_PATH=""
OUT_DIR="dist"
VERSION="0.2.0"

usage() {
    cat <<'EOF'
Usage: scripts/bundle-app.sh [options]

Assemble and code-sign VaporBrowser.app for macOS.

Options:
  --binary <path>     Path to compiled vapor-browser binary
                      (default: .build/release/vapor-browser; built if missing)
  --out <dir>         Output directory for VaporBrowser.app (default: dist)
  --version <ver>     Bundle version string (default: 0.2.0)
  -h, --help          Show this help message

Environment:
  APPLE_DEVELOPER_ID  Developer ID Application signing identity.
                      If unset, uses ad-hoc signing (`codesign --sign -`).
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --binary)
            [[ $# -ge 2 ]] || { echo "error: --binary requires a path argument" >&2; exit 1; }
            BINARY_PATH="$2"
            shift 2
            ;;
        --out)
            [[ $# -ge 2 ]] || { echo "error: --out requires a directory argument" >&2; exit 1; }
            OUT_DIR="$2"
            shift 2
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "error: --version requires a version argument" >&2; exit 1; }
            VERSION="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "$BINARY_PATH" ]]; then
    BINARY_PATH="$REPO_ROOT/.build/release/vapor-browser"
    if [[ ! -x "$BINARY_PATH" ]]; then
        echo "==> Building vapor-browser (release)..."
        (
            cd "$REPO_ROOT"
            swift build -c release
        )
    fi
fi

if [[ ! -x "$BINARY_PATH" ]]; then
    echo "error: binary not found or not executable at $BINARY_PATH" >&2
    exit 1
fi

APP_PATH="${OUT_DIR%/}/VaporBrowser.app"
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

echo "==> Assembling $APP_PATH (v$VERSION)..."
rm -rf "$APP_PATH"
mkdir -p "$MACOS_DIR"
install -m 755 "$BINARY_PATH" "$MACOS_DIR/vapor-browser"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>town.vapor.browser</string>
    <key>CFBundleName</key>
    <string>Vapor Browser</string>
    <key>CFBundleDisplayName</key>
    <string>Vapor Browser</string>
    <key>CFBundleExecutable</key>
    <string>vapor-browser</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

if [[ -n "${APPLE_DEVELOPER_ID:-}" ]]; then
    echo "==> Signing $APP_PATH with Developer ID ($APPLE_DEVELOPER_ID)..."
    codesign --force --options runtime --timestamp --sign "$APPLE_DEVELOPER_ID" "$APP_PATH"
else
    echo "==> Signing $APP_PATH (ad-hoc)..."
    codesign --force --sign - "$APP_PATH"
fi

echo "==> Verifying code signature..."
codesign --verify --strict "$APP_PATH"
echo "==> Bundled $APP_PATH"
