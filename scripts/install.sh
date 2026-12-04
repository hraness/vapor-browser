#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"
INSTALL_VAPOR_PLUGIN=false

usage() {
    cat <<'EOF'
Usage: scripts/install.sh [options]

Options:
  --prefix <dir>      Install directory (default: ~/.local/bin or $INSTALL_DIR)
  --vapor-plugin      Also install ~/.config/vapor/plugins/browser/plugin.toml
  -h, --help          Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ $# -ge 2 ]] || { echo "error: --prefix requires a directory argument" >&2; exit 1; }
            INSTALL_DIR="$2"
            shift 2
            ;;
        --vapor-plugin)
            INSTALL_VAPOR_PLUGIN=true
            shift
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

echo "==> Building vapor-browser (release)..."
(
    cd "$REPO_ROOT"
    swift build -c release
)

BIN_SRC="$REPO_ROOT/.build/release/vapor-browser"
if [[ ! -x "$BIN_SRC" ]]; then
    echo "error: expected built binary at $BIN_SRC" >&2
    exit 1
fi

mkdir -p "$INSTALL_DIR"
install -m 755 "$BIN_SRC" "$INSTALL_DIR/vapor-browser"
echo "==> Installed $INSTALL_DIR/vapor-browser"

if [[ "$INSTALL_VAPOR_PLUGIN" == "true" ]]; then
    PLUGIN_DIR="$HOME/.config/vapor/plugins/browser"
    mkdir -p "$PLUGIN_DIR"
    cat > "$PLUGIN_DIR/plugin.toml" <<EOF
name = "browser"
mode = "mcp"
command = ["$INSTALL_DIR/vapor-browser", "mcp"]
description = "Shared multi-profile macOS WKWebView browser daemon"
EOF
    echo "==> Installed Vapor plugin manifest at $PLUGIN_DIR/plugin.toml"
fi

cat <<EOF

Next steps:
  1. Ensure $INSTALL_DIR is on your PATH.
  2. Connect your coding agent(s):

     # CLI-first skill for terminal agents (Claude Code, Codex, OpenCode, Antigravity):
     vapor-browser skill

     # Or print ready-to-paste MCP configuration (stdio / remote HTTP):
     vapor-browser mcp-config

     Supported agents:
       Claude Code, Codex, Antigravity, OpenCode, Cursor, Windsurf, Zed, Goose

  3. Sign in once to a persistent profile (interactive human handoff):

     vapor-browser login work

  4. Start the shared browser daemon (optional; local CLI commands auto-start it):

     vapor-browser serve
EOF
