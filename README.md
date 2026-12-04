# vapor-browser

Standalone, agent-agnostic macOS `WKWebView` browser daemon and MCP server that lets all of your coding agents share persistent, isolated browser profiles across tools, sessions, and subscription rotations—locally on macOS, or remotely from any machine (another Mac, a Linux devbox, or a cloud VM) over `rex forward` or Tailscale.

[![CI](https://github.com/hraness/vapor-browser/actions/workflows/ci.yml/badge.svg)](https://github.com/hraness/vapor-browser/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
&nbsp;·&nbsp;
**[vapor.town](https://vapor.town)**
&nbsp;·&nbsp;
**[vapor](https://github.com/hraness/vapor)**
&nbsp;·&nbsp;
**[vapor-plugin-claude-reset](https://github.com/hraness/vapor-plugin-claude-reset)**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/architecture-light.svg">
  <img alt="vapor-browser architecture diagram" src="docs/diagrams/architecture-dark.svg" width="100%">
</picture>

## Why `vapor-browser`?

- **Decouple browser profiles from LLM subscriptions:** Cookies, `localStorage`, and authenticated sessions live in named, isolated `WKWebsiteDataStore` containers (`default`, `work`, `staging`, `personal`, `claude:<id>`). Rotate accounts via [Vapor](https://github.com/hraness/vapor) or switch between Claude Code, Codex, and Antigravity without ever losing your browser logins.
- **Native macOS `WKWebView`—zero Chrome driver hacks:** Runs WebKit directly without attaching CDP/remote debugging to your personal Chrome profile, maintaining flaky browser extensions, or fighting per-site permission popups.
- **Deterministic `@eN` ref snapshots with stale-epoch guards:** `browser_snapshot` returns a compact, token-efficient interactive element tree (`@e1`, `@e2`, …) tied to a monotonically increasing per-tab epoch. Any navigation or fresh snapshot invalidates prior refs so agents fail closed instead of clicking stale elements.
- **Instant human-in-the-loop handoff:** Run `vapor-browser login <profile>` (or call `browser_show_window` / `vapor-browser show`) to open a visible WebKit window backed by that profile's persistent data store. Complete SSO, passkeys, 2FA, or CAPTCHAs yourself, close the window, and let agents resume with the authenticated session.
- **Local or remote from any machine:** Connect locally on macOS via stdio (`vapor-browser mcp`) or remotely from any machine—another Mac, a Linux devbox, or a cloud VM—via Streamable HTTP (`POST /mcp`) over `rex forward` or Tailscale.
- **Formally verified session ledger:** Core multi-profile tab isolation and ref-epoch safety invariants are specified in TLA+ (`specs/BrowserSession.tla`), model-checked with TLC, and stress-tested across 100 deterministic simulation seeds (`100 × 150` steps).

## Supported Agents

Generate a ready-to-paste MCP configuration for any supported client in one command with `vapor-browser mcp-config --agent <name>`:

| Agent | Transport | Default Config Target | One-Command Config |
| --- | --- | --- | --- |
| **Claude Code** | stdio | `.mcp.json` | `vapor-browser mcp-config --agent claude` |
| **OpenAI Codex CLI** | stdio | `~/.codex/config.toml` | `vapor-browser mcp-config --agent codex` |
| **Google Antigravity** | stdio | `~/.gemini/antigravity/mcp_config.json` | `vapor-browser mcp-config --agent antigravity` |
| **OpenCode** | stdio | `opencode.json` | `vapor-browser mcp-config --agent opencode` |
| **Cursor** | stdio | `.cursor/mcp.json` | `vapor-browser mcp-config --agent cursor` |
| **Windsurf** | stdio | `~/.codeium/windsurf/mcp_config.json` | `vapor-browser mcp-config --agent windsurf` |
| **Zed** | stdio | `~/.config/zed/settings.json` | `vapor-browser mcp-config --agent zed` |
| **Goose** | stdio | `~/.config/goose/config.yaml` | `vapor-browser mcp-config --agent goose` |
| **Generic / Remote HTTP** | stdio + Streamable HTTP (`POST /mcp`) | `mcp.json` | `vapor-browser mcp-config --agent generic --url http://127.0.0.1:7846` |

Pass `--json` to emit machine-readable output, or omit `--agent` to print all targets at once.

## Install & Quick Start

### 1. Build & install from source (macOS 14+)

```bash
git clone https://github.com/hraness/vapor-browser.git
cd vapor-browser
./scripts/install.sh
```

This builds the release binary and installs it to `~/.local/bin/vapor-browser` (override with `--prefix <dir>` or `INSTALL_DIR`). To also register the optional Vapor plugin manifest at `~/.config/vapor/plugins/browser/plugin.toml`:

```bash
./scripts/install.sh --vapor-plugin
```

### 2. Authenticate a persistent profile (human handoff)

```bash
vapor-browser login work --url https://github.com
```

Sign in inside the native macOS WebKit window (SSO, passkeys, 2FA, CAPTCHA), then close the window. Cookies and storage persist under the `work` `WKWebsiteDataStore` container (deterministic UUIDv5 namespace shared with [`vapor-plugin-claude-reset`](https://github.com/hraness/vapor-plugin-claude-reset) for `claude:<id>` profiles).

### 3. Start the shared browser daemon

```bash
vapor-browser serve
```

By default the daemon listens on `127.0.0.1:7846` and serves:
- `POST /mcp` — Streamable HTTP MCP (JSON-RPC 2.0), also used by the local `vapor-browser mcp` stdio proxy
- `POST /rpc` — Typed RPC for direct CLI subcommands
- `GET /health` — Daemon liveness check
- `GET /profiles` — Known profiles and their `WKWebsiteDataStore` UUIDs

Override the bind address with `vapor-browser serve --listen <host:port>` (or `VAPOR_BROWSER_URL`).

### 4. Connect your coding agents

```bash
vapor-browser mcp-config
```

Local agents run `vapor-browser mcp` (stdio proxy to the running daemon; pass `--standalone` to run in-process without a shared daemon).

### 5. Connect remotely from any machine (`rex forward` or Tailscale)

Run `vapor-browser serve` on your Mac, then reach it from another Mac, a Linux devbox, or a cloud VM:

- **Over `rex forward`:**
  ```bash
  rex forward 7846:127.0.0.1:7846
  ```
  Then point your remote MCP client at `http://127.0.0.1:7846/mcp` (Streamable HTTP) or set `VAPOR_BROWSER_URL=http://127.0.0.1:7846`.
- **Over Tailscale:**
  Bind the daemon to your Mac's Tailscale IP (`vapor-browser serve --listen <tailscale-ip>:7846`) and point remote MCP clients on any Tailscale-connected Mac, Linux devbox, or cloud VM at `http://<tailscale-ip>:7846/mcp`.

## MCP Tools

`vapor-browser` exposes 10 canonical MCP tools across both stdio (`vapor-browser mcp`) and Streamable HTTP (`POST /mcp`):

| Tool | Description | Key Parameters |
| --- | --- | --- |
| `browser_tabs` | List open browser tabs, optionally filtered by profile. | `profile?` |
| `browser_open` | Open a new tab bound to an isolated persistent WebKit profile. | `url?`, `profile?` |
| `browser_navigate` | Navigate an existing tab; increments snapshot epoch and invalidates old refs. | `tabId`, `url` |
| `browser_snapshot` | Capture a compact interactive element tree (`@e1`, `@e2`, …) and current epoch. | `tabId` |
| `browser_click` | Click a ref at a specific snapshot epoch; fails closed if the epoch is stale. | `tabId`, `ref`, `epoch` |
| `browser_type` | Type text into an input/textbox ref at a specific epoch, optionally submitting. | `tabId`, `ref`, `text`, `epoch`, `submit?` |
| `browser_eval` | Evaluate a JavaScript expression inside a tab and return its JSON result. | `tabId`, `expression` |
| `browser_screenshot` | Capture a PNG screenshot of a tab, optionally writing it to a file path. | `tabId`, `path?` |
| `browser_close` | Close an open tab and release its resources. | `tabId` |
| `browser_show_window` | Show or hide the native WebKit window for human sign-in or visual inspection. | `tabId?`, `visible?` |

Every tool also has a matching direct CLI subcommand (`tabs`, `open`, `navigate`, `snapshot`, `click`, `type`, `eval`, `screenshot`, `close`, `show`, plus `health` and `profiles`).

## Formal Verification

`BrowserSessionLedger` is modeled in TLA+ ([`specs/BrowserSession.tla`](specs/BrowserSession.tla)) and verified with both TLC model checking and deterministic simulation testing (DST):

| Verification Layer | Artifact / Suite | Guarantee |
| --- | --- | --- |
| **TLA+ Safety** | `ProfileIsolation` / `ProfileIsolationStep` | A tab's bound profile never changes once opened; open and closed tab sets stay strictly disjoint. |
| **TLA+ Safety** | `MonotonicEpoch` | A tab's snapshot epoch strictly increases on every `Navigate` and `Snapshot` and never regresses. |
| **TLA+ Safety** | `NoStaleRefAction` | `ActOnRef` succeeds iff the tab is open, `expectedEpoch` equals the current `tabEpoch`, and the ref exists in the latest snapshot. |
| **TLA+ Safety** | `ClosedTabImmutable` | Closed tabs hold no active refs and reject all subsequent navigation, snapshots, and actions. |
| **100-Seed DST** | `Tests/VaporBrowserCoreTests/SimulationTests.swift` | Runs 100 deterministic SplitMix64 seeds × 150 steps, asserting all invariants after every transition and validating exported JSONL traces with `specs/validate_trace.py`. |

Run the formal check and trace validator:

```bash
bash specs/check.sh
python3 specs/validate_trace.py path/to/trace.jsonl
```

## Development

```bash
swift build
swift test
bash specs/check.sh
```

To regenerate the architecture diagrams after editing `docs/diagrams/generate.py`:

```bash
python3 docs/diagrams/generate.py
```

## Ecosystem

- **[vapor.town](https://vapor.town)** — Agent tooling ecosystem
- **[vapor](https://github.com/hraness/vapor)** — Subscription rotation & plugin host for coding agents
- **[vapor-plugin-claude-reset](https://github.com/hraness/vapor-plugin-claude-reset)** — Shares the deterministic UUIDv5 `WKWebsiteDataStore` namespace (`claude:<id>`) with `vapor-browser`

## License

MIT — see [LICENSE](LICENSE).
