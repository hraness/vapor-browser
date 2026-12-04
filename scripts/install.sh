#!/bin/sh
set -eu

REPO="${VAPOR_BROWSER_REPO:-hraness/vapor-browser}"
APP_DIR="${APP_DIR:-$HOME/Applications}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"
INSTALL_VAPOR_PLUGIN=false
FROM_RELEASE=false
RELEASE_VERSION=""

usage() {
    cat <<'EOF'
Usage: install.sh [options]

Install VaporBrowser.app into <app-dir> and symlink the CLI into <prefix>.
When piped via `curl ... | sh` (or when --from-release / --version is passed),
downloads the prebuilt signed macOS release from GitHub Releases and verifies
its SHA-256 checksum. When run from a local checkout without --from-release,
builds VaporBrowser.app from source.

Options:
  --app-dir <dir>     App bundle directory (default: ~/Applications or $APP_DIR)
  --prefix <dir>      CLI symlink directory (default: ~/.local/bin or $INSTALL_DIR)
  --vapor-plugin      Also install ~/.config/vapor/plugins/browser/plugin.toml
  --from-release      Download prebuilt release from GitHub Releases instead of building
  --version <X.Y.Z>   Install a specific release version (implies --from-release)
  -h, --help          Show this help message
EOF
}

expand_tilde() {
    case "$1" in
        "~")
            printf '%s\n' "$HOME"
            ;;
        "~/"*)
            printf '%s/%s\n' "$HOME" "${1#\~/}"
            ;;
        *)
            printf '%s\n' "$1"
            ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --app-dir)
            if [ $# -lt 2 ]; then
                echo "error: --app-dir requires a directory argument" >&2
                exit 1
            fi
            APP_DIR="$2"
            shift 2
            ;;
        --prefix)
            if [ $# -lt 2 ]; then
                echo "error: --prefix requires a directory argument" >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --vapor-plugin)
            INSTALL_VAPOR_PLUGIN=true
            shift
            ;;
        --from-release)
            FROM_RELEASE=true
            shift
            ;;
        --version)
            if [ $# -lt 2 ]; then
                echo "error: --version requires a version argument (e.g. 0.2.0)" >&2
                exit 1
            fi
            RELEASE_VERSION="${2#v}"
            FROM_RELEASE=true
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

if [ "$(uname -s)" != "Darwin" ]; then
    echo "error: vapor-browser requires macOS (detected $(uname -s))" >&2
    exit 1
fi

LOCAL_REPO_ROOT=""
if [ -n "${0:-}" ] && [ -f "$0" ]; then
    SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    CANDIDATE_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
    if [ -f "$CANDIDATE_ROOT/Package.swift" ] && [ -f "$CANDIDATE_ROOT/scripts/bundle-app.sh" ]; then
        LOCAL_REPO_ROOT="$CANDIDATE_ROOT"
    fi
fi

if [ -z "$LOCAL_REPO_ROOT" ]; then
    FROM_RELEASE=true
fi

STAGE_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT INT TERM

if [ "$FROM_RELEASE" = "true" ]; then
    if [ -z "$RELEASE_VERSION" ]; then
        echo "==> Resolving latest vapor-browser release from github.com/${REPO}..."
        LATEST_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest" || true)"
        TAG="${LATEST_URL##*/}"
        case "$TAG" in
            v*)
                RELEASE_VERSION="${TAG#v}"
                ;;
            *)
                echo "error: could not resolve latest release tag for ${REPO} (got: '${LATEST_URL}')" >&2
                echo "hint: specify --version <X.Y.Z> or build from a local checkout." >&2
                exit 1
                ;;
        esac
    else
        TAG="v${RELEASE_VERSION}"
    fi

    ARCHIVE_NAME="VaporBrowser-${RELEASE_VERSION}-macos.zip"
    BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"

    echo "==> Downloading ${ARCHIVE_NAME} (${TAG})..."
    curl -fsSL "${BASE_URL}/${ARCHIVE_NAME}" -o "${STAGE_DIR}/${ARCHIVE_NAME}"
    curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${STAGE_DIR}/SHA256SUMS"

    echo "==> Verifying SHA-256 checksum..."
    (
        cd "$STAGE_DIR"
        shasum -a 256 -c SHA256SUMS
    )

    echo "==> Extracting ${ARCHIVE_NAME}..."
    mkdir -p "${STAGE_DIR}/extracted"
    ditto -xk "${STAGE_DIR}/${ARCHIVE_NAME}" "${STAGE_DIR}/extracted"

    APP_SRC="${STAGE_DIR}/extracted/VaporBrowser.app"
    if [ ! -d "$APP_SRC" ]; then
        echo "error: expected VaporBrowser.app inside ${ARCHIVE_NAME}" >&2
        exit 1
    fi
else
    echo "==> Building vapor-browser (release)..."
    (
        cd "$LOCAL_REPO_ROOT"
        swift build -c release
    )

    BIN_SRC="${LOCAL_REPO_ROOT}/.build/release/vapor-browser"
    if [ ! -x "$BIN_SRC" ]; then
        echo "error: expected built binary at $BIN_SRC" >&2
        exit 1
    fi

    "${LOCAL_REPO_ROOT}/scripts/bundle-app.sh" --binary "$BIN_SRC" --out "$STAGE_DIR"
    APP_SRC="${STAGE_DIR}/VaporBrowser.app"
fi

APP_DIR="$(expand_tilde "$APP_DIR")"
INSTALL_DIR="$(expand_tilde "$INSTALL_DIR")"
mkdir -p "$APP_DIR"
APP_DIR="$(CDPATH= cd -- "$APP_DIR" && pwd)"
mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(CDPATH= cd -- "$INSTALL_DIR" && pwd)"

APP_DEST="${APP_DIR%/}/VaporBrowser.app"
APP_BIN="${APP_DEST}/Contents/MacOS/vapor-browser"

rm -rf "$APP_DEST"
ditto "$APP_SRC" "$APP_DEST"
echo "==> Installed $APP_DEST"

ln -sfn "$APP_BIN" "${INSTALL_DIR}/vapor-browser"
echo "==> Symlinked ${INSTALL_DIR}/vapor-browser -> $APP_BIN"

if [ "$INSTALL_VAPOR_PLUGIN" = "true" ]; then
    PLUGIN_DIR="${HOME}/.config/vapor/plugins/browser"
    mkdir -p "$PLUGIN_DIR"
    cat > "${PLUGIN_DIR}/plugin.toml" <<EOF
name = "browser"
mode = "mcp"
command = ["${INSTALL_DIR}/vapor-browser", "mcp"]
description = "Shared multi-profile macOS WKWebView browser daemon"
EOF
    echo "==> Installed Vapor plugin manifest at ${PLUGIN_DIR}/plugin.toml"
fi

cat <<EOF

Next steps:
  1. Ensure ${INSTALL_DIR} is on your PATH.
  2. (Optional) Run the shared daemon automatically via LaunchAgent:

     vapor-browser service install

  3. Sign in once to a persistent profile (interactive human handoff):

     vapor-browser login work

  4. Connect your coding agent(s):

     # CLI-first skill for terminal agents (Claude Code, Codex, OpenCode, Antigravity):
     vapor-browser skill

     # Or print ready-to-paste MCP configuration (stdio / remote HTTP):
     vapor-browser mcp-config
EOF
