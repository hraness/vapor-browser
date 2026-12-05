#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LIFECYCLE_SWIFT="$REPO_ROOT/Sources/VaporBrowserCore/Lifecycle.swift"

DEFAULT_VERSION="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+current[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$LIFECYCLE_SWIFT" | head -n 1)"
DEFAULT_BUILD_NUMBER="$(sed -nE 's/^[[:space:]]*public[[:space:]]+static[[:space:]]+let[[:space:]]+buildNumber[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$LIFECYCLE_SWIFT" | head -n 1)"

BINARY_PATH=""
OUT_DIR="dist"
VERSION="${DEFAULT_VERSION:-0.3.0}"
BUILD_NUMBER="${DEFAULT_BUILD_NUMBER:-3}"

usage() {
    cat <<EOF
Usage: scripts/bundle-app.sh [options]

Assemble and code-sign VaporBrowser.app for macOS with embedded Sparkle.framework.

Options:
  --binary <path>       Path to compiled vapor-browser binary
                        (default: .build/release/vapor-browser; built if missing)
  --out <dir>           Output directory for VaporBrowser.app (default: dist)
  --version <ver>       Bundle short version string (default: ${VERSION})
  --build-number <num>  Bundle build number / CFBundleVersion (default: ${BUILD_NUMBER})
  -h, --help            Show this help message

Environment:
  APPLE_DEVELOPER_ID    Developer ID Application signing identity.
                        If unset, uses ad-hoc signing (\`codesign --sign -\`).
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
        --build-number)
            [[ $# -ge 2 ]] || { echo "error: --build-number requires a build number argument" >&2; exit 1; }
            BUILD_NUMBER="$2"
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

SPARKLE_SRC="$REPO_ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [[ ! -d "$SPARKLE_SRC" ]]; then
    SPARKLE_SRC="$(find "$REPO_ROOT/.build/artifacts" -path "*/macos-*/Sparkle.framework" -type d 2>/dev/null | head -n 1 || true)"
fi
if [[ -z "$SPARKLE_SRC" || ! -d "$SPARKLE_SRC" ]]; then
    echo "error: Sparkle.framework not found under $REPO_ROOT/.build/artifacts" >&2
    exit 1
fi

if [[ "$OUT_DIR" == *.app ]]; then
    APP_PATH="$OUT_DIR"
else
    APP_PATH="${OUT_DIR%/}/VaporBrowser.app"
fi
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
SPARKLE_DST="$FRAMEWORKS_DIR/Sparkle.framework"

echo "==> Assembling $APP_PATH (v$VERSION, build $BUILD_NUMBER)..."
rm -rf "$APP_PATH"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"
install -m 755 "$BINARY_PATH" "$MACOS_DIR/vapor-browser"

ICON_SRC="$REPO_ROOT/Resources/AppIcon.icns"
if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"
else
    echo "warning: AppIcon.icns not found at $ICON_SRC (run scripts/generate-icon.sh)" >&2
fi

echo "==> Embedding Sparkle.framework via ditto..."
ditto "$SPARKLE_SRC" "$SPARKLE_DST"

echo "==> Configuring @rpath on vapor-browser..."
existing_rpaths="$(otool -l "$MACOS_DIR/vapor-browser" | awk '/cmd LC_RPATH/{flag=1; next} flag && /path /{print $2; flag=0}')"
has_frameworks_rpath="false"
while IFS= read -r rpath; do
    [[ -n "$rpath" ]] || continue
    if [[ "$rpath" == "@executable_path/../Frameworks" ]]; then
        has_frameworks_rpath="true"
    elif [[ "$rpath" == *"/.build/"* ]]; then
        install_name_tool -delete_rpath "$rpath" "$MACOS_DIR/vapor-browser"
    fi
done <<< "$existing_rpaths"

if [[ "$has_frameworks_rpath" != "true" ]]; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/vapor-browser"
fi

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
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>SUFeedURL</key>
    <string>https://github.com/hraness/vapor-browser/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>xGTS/XMx40zx4cg4pYuaosFSzpG27wYBP2C+2ik7i44=</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUAutomaticallyUpdate</key>
    <true/>
</dict>
</plist>
EOF

sign_item() {
    local target="$1"
    shift
    if [[ -n "${APPLE_DEVELOPER_ID:-}" ]]; then
        codesign --force --options runtime --timestamp --sign "$APPLE_DEVELOPER_ID" "$@" "$target"
    else
        codesign --force --sign - "$@" "$target"
    fi
}

if [[ -n "${APPLE_DEVELOPER_ID:-}" ]]; then
    echo "==> Signing $APP_PATH inside-out with Developer ID ($APPLE_DEVELOPER_ID)..."
else
    echo "==> Signing $APP_PATH inside-out (ad-hoc)..."
fi

SPARKLE_V="$SPARKLE_DST/Versions/B"
if [[ -d "$SPARKLE_V/XPCServices/Installer.xpc" ]]; then
    sign_item "$SPARKLE_V/XPCServices/Installer.xpc"
fi
if [[ -d "$SPARKLE_V/XPCServices/Downloader.xpc" ]]; then
    sign_item "$SPARKLE_V/XPCServices/Downloader.xpc" --preserve-metadata=entitlements
fi
if [[ -f "$SPARKLE_V/Autoupdate" ]]; then
    sign_item "$SPARKLE_V/Autoupdate"
fi
if [[ -f "$SPARKLE_V/Updater.app/Contents/MacOS/Updater" ]]; then
    sign_item "$SPARKLE_V/Updater.app/Contents/MacOS/Updater"
fi
if [[ -d "$SPARKLE_V/Updater.app" ]]; then
    sign_item "$SPARKLE_V/Updater.app"
fi
sign_item "$SPARKLE_DST"
sign_item "$MACOS_DIR/vapor-browser"
sign_item "$APP_PATH"

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
echo "==> Bundled $APP_PATH"
