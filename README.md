<p align="center">
  <a href="https://vapor.town">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://vapor.town/brand/vapor-mark-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://vapor.town/brand/vapor-mark-light.svg" />
      <img alt="Vapor" src="https://vapor.town/brand/vapor-mark-dark.svg" width="80" height="80" />
    </picture>
  </a>
</p>

<h1 align="center">vapor-browser</h1>

<p align="center">
  Persistent, isolated macOS <code>WKWebView</code> browser daemon and MCP server for coding agents.
  <br />
  Share authenticated browser profiles across tools, sessions, and subscription rotations—locally or over <code>rex forward</code> / Tailscale.
  <br />
  <a href="#about">About</a>
  ·
  <a href="#install--quick-start">Install</a>
  ·
  <a href="#supported-agents">Agents</a>
  ·
  <a href="https://vapor.town/docs/getting-started">Documentation</a>
  ·
  <a href="https://vapor.town">vapor.town</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/architecture-light.svg">
  <img alt="vapor-browser architecture diagram" src="docs/diagrams/architecture-dark.svg" width="100%">
</picture>

## About

`vapor-browser` decouples browser sessions from LLM subscriptions. Cookies, `localStorage`, and authenticated logins live inside named, isolated macOS `WKWebsiteDataStore` containers—no Chrome remote debugging hacks, no flaky browser extensions, and no re-authenticating when [Vapor](https://github.com/hraness/vapor) rotates accounts or when you switch between Claude Code, Codex, and Antigravity.

## Why `vapor-browser`?

- **Decouple browser profiles from LLM subscriptions:** Cookies, `localStorage`, and authenticated sessions live in named, isolated `WKWebsiteDataStore` containers (`default`, `work`, `staging`, `personal`, `claude:<id>`). Rotate accounts via [Vapor](https://github.com/hraness/vapor) or switch between Claude Code, Codex, and Antigravity without ever losing your browser logins.
- **Native macOS `WKWebView`—zero Chrome driver hacks:** Runs WebKit directly without attaching CDP/remote debugging to your personal Chrome profile, maintaining flaky browser extensions, or fighting per-site permission popups.
- **Deterministic `@eN` ref snapshots with stale-epoch guards:** `browser_snapshot` returns a compact, token-efficient interactive element tree (`@e1`, `@e2`, …) tied to a monotonically increasing per-tab epoch. Any navigation or fresh snapshot invalidates prior refs so agents fail closed instead of clicking stale elements.
- **Instant human-in-the-loop handoff:** Run `vapor-browser login <profile>` (or call `browser_show_window` / `vapor-browser show`) to open a visible WebKit window backed by that profile's persistent data store. Complete SSO, passkeys, 2FA, or CAPTCHAs yourself, then choose **Return to agent**. The agent resumes while the same authenticated page stays open.
- **Local or remote from any machine:** Connect locally on macOS via stdio (`vapor-browser mcp`) or remotely from any machine—another Mac, a Linux devbox, or a cloud VM—via Streamable HTTP (`POST /mcp`) over `rex forward` or Tailscale.
- **Formally verified session ledger:** Core multi-profile tab isolation and ref-epoch safety invariants are specified in TLA+ (`specs/BrowserSession.tla`), model-checked with TLC, and stress-tested across 100 deterministic simulation seeds (`100 × 150` steps).

## Supported Agents

> **CLI-First for Terminal Agents (`vapor-browser skill`)**
> Terminal coding agents with shell access (Claude Code, Codex, OpenCode, Antigravity) can drive `vapor-browser` directly via the CLI + [`skills/vapor-browser/SKILL.md`](skills/vapor-browser/SKILL.md) (4×–10× fewer tokens, zero MCP tool-schema tax, and automatic local daemon startup on `127.0.0.1:7846`). Run `vapor-browser skill` to print or install the skill. GUI editors and remote clients use MCP via stdio (`vapor-browser mcp`) or Streamable HTTP (`POST /mcp`).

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

### 1. Install (macOS 14+, zero Xcode required)

```bash
curl -fsSL https://raw.githubusercontent.com/hraness/vapor-browser/main/scripts/install.sh | sh
```

This downloads the latest signed macOS release of `VaporBrowser.app` (`CFBundleIdentifier: town.vapor.browser`), verifies its SHA-256 checksum, installs it to `~/Applications/VaporBrowser.app`, and symlinks `~/.local/bin/vapor-browser` to its executable—preserving a stable macOS bundle identity for `WKWebsiteDataStore`, Passkeys, and AutoFill.

Override locations or pin a version with `sh -s --` (`--app-dir /Applications`, `--prefix <dir>`, `--version <X.Y.Z>`), or add `--vapor-plugin` to also register `~/.config/vapor/plugins/browser/plugin.toml`:

```bash
curl -fsSL https://raw.githubusercontent.com/hraness/vapor-browser/main/scripts/install.sh | sh -s -- --vapor-plugin
```

**Or build & install from source** (requires Xcode / Swift 6 toolchain):

```bash
git clone https://github.com/hraness/vapor-browser.git
cd vapor-browser
./scripts/install.sh
```

### 2. Authenticate a persistent profile (human handoff)

```bash
vapor-browser login work https://github.com
```

Sign in inside the native macOS WebKit window (SSO, passkeys, 2FA, CAPTCHA), then choose **Return to agent**. The CLI returns `status: done` and the page stays open with an inactive **Returned** state and a **Hide** action. **Cancel**, Escape during an active handoff, or closing the window returns `status: cancelled` and hides it. Showing the tab again starts a fresh handoff. Cookies and storage persist under the `work` `WKWebsiteDataStore` container (deterministic UUIDv5 namespace shared with [`vapor-plugin-claude-reset`](https://github.com/hraness/vapor-plugin-claude-reset) for `claude:<id>` profiles).

`login` uses the persistent Browser daemon, so its window can outlive the CLI request. Local first use follows the same automatic daemon startup as other CLI commands. If startup fails, run `vapor-browser serve` or `vapor-browser service install` on the Browser Mac, then retry. A configured remote daemon must already be running there.

### 3. Start the shared browser daemon (auto-starts locally)

Local CLI commands automatically start the daemon on `127.0.0.1:7846` if it isn't already running. To keep it running in the background across logins via macOS `LaunchAgent`:

```bash
vapor-browser service install    # install & start LaunchAgent
vapor-browser service status     # inspect service & daemon health
vapor-browser service uninstall  # stop & remove LaunchAgent
```

Or run it explicitly (with optional LRU tab cap, idle tab reaper, and automatic macOS memory-pressure eviction):

```bash
vapor-browser serve --max-tabs 16 --idle-ttl 30m
```

By default the daemon listens on `127.0.0.1:7846` and serves:
- `POST /mcp` — Streamable HTTP MCP (JSON-RPC 2.0), also used by the local `vapor-browser mcp` stdio proxy
- `POST /rpc` — Typed RPC for direct CLI subcommands
- `GET /health` — Daemon liveness check
- `GET /profiles` — Known profiles and their `WKWebsiteDataStore` UUIDs

Override the bind address with `vapor-browser serve --listen <host:port>` (or `VAPOR_BROWSER_URL`).

#### Who can call the daemon

A request to the daemon can operate a signed-in profile, so the daemon is strict about who sends one:

- **Web pages cannot.** Any request with an `Origin` header is refused before its body is read, preflights are refused, and no CORS headers are sent. A page open in Safari or Chrome on the same Mac cannot operate your profiles. `--allow-origin http://localhost:6274` admits one specific origin if you need a browser-based MCP client.
- **Rebound hostnames cannot.** The `Host` header must be a loopback name, the `--listen` host, or a name passed with `--allow-host`.
- **Other machines need a token.** The daemon will not listen on a non-loopback address without `--auth-token-file <path>` (or `VAPOR_BROWSER_SERVE_TOKEN`). The file must be readable only by you (`chmod 600`). `--allow-unauthenticated` overrides this for a network you fully control; anything that can reach the port can then drive every signed-in profile.
- **Local processes can.** On `127.0.0.1` the daemon trusts processes on this Mac, like any local developer tool. Add `--auth-token-file` to require a token from them as well.

### 4. Connect your coding agents

```bash
vapor-browser skill       # CLI-first skill for terminal coding agents
vapor-browser mcp-config  # MCP config for GUI / remote clients
```

Local MCP clients run `vapor-browser mcp` (stdio proxy to the running daemon; pass `--standalone` to run in-process without a shared daemon).

### 5. Connect remotely from any machine (`rex forward` or Tailscale)

Run `vapor-browser serve` on your Mac, then reach it from another Mac, a Linux devbox, or a cloud VM:

- **Over `rex forward`:**
  ```bash
  rex forward 7846:127.0.0.1:7846
  ```
  Then point your remote MCP client at `http://127.0.0.1:7846/mcp` (Streamable HTTP) or set `VAPOR_BROWSER_URL=http://127.0.0.1:7846`.
- **Over Tailscale:**
  Every device on the tailnet can reach that address, so the daemon requires a token there:
  ```bash
  mkdir -p ~/.config/vapor-browser
  (umask 077; openssl rand -hex 24 > ~/.config/vapor-browser/token)
  vapor-browser serve --listen <tailscale-ip>:7846 --auth-token-file ~/.config/vapor-browser/token
  ```
  On the other machine, give MCP clients `http://<tailscale-ip>:7846/mcp` with the header `Authorization: Bearer <token>`, or set `VAPOR_BROWSER_URL` and `VAPOR_BROWSER_TOKEN` for the CLI. Add `--allow-host <name>` to use a MagicDNS name. `vapor-browser service install` takes the same flags. The connection is plain HTTP; Tailscale encrypts it in transit.

## CLI & MCP Tools

`vapor-browser` exposes canonical browser operations as direct CLI subcommands and across both stdio (`vapor-browser mcp`) and Streamable HTTP (`POST /mcp`):

| CLI Subcommand | MCP Tool | Description | Key Flags / Parameters |
| --- | --- | --- | --- |
| `tabs` | `browser_tabs` | List open browser tabs, optionally filtered by profile. | `--profile <name>` |
| `open` | `browser_open` | Open a new tab bound to an isolated persistent profile or an ephemeral clean-room store. | `[url]`, `--profile <name>`, `--ephemeral` |
| `navigate` | `browser_navigate` | Navigate an existing tab; increments snapshot epoch and invalidates old refs. | `<tabId> <url>` |
| `wait` | `browser_wait` | Wait for a CSS selector or visible text before snapshotting. | `<tabId>`, `--selector`, `--text`, `--timeout` |
| `snapshot` | `browser_snapshot` | Capture a compact interactive element tree (`@e1`, `@e2`, …) and current epoch. | `<tabId>`, `--selector`, `--max-elements`, `--out`, `--json` |
| `click` | `browser_click` | Click a ref at a snapshot epoch (fails closed if stale), or click viewport coordinates. | `<tabId> <@eN> --epoch <N>` or `--xy <x> <y>` |
| `type` | `browser_type` | Type text into an input/textbox ref at a specific epoch, optionally submitting. | `<tabId> <@eN> <text> --epoch <N>`, `--submit` |
| `press` | `browser_press` | Dispatch a keyboard key press (e.g., `Enter`, `Escape`, `Tab`). | `<tabId> <key>` |
| `back` / `reload` | `browser_back` / `browser_reload` | Navigate back in history or reload the current page. | `<tabId>` |
| `logs` | `browser_logs` | Read captured console warnings/errors and page/network failures. | `<tabId>`, `--clear` |
| `eval` | `browser_eval` | Evaluate a JavaScript expression inside a tab and return its JSON result. | `<tabId> <expression>` |
| `screenshot` | `browser_screenshot` | Capture a PNG screenshot, optionally annotated with `@eN` overlays. | `<tabId>`, `--annotate`, `--out <file>` |
| `close` | `browser_close` | Close an open tab and release its resources. | `<tabId>` |
| `show` | `browser_show_window` | Show or hide the native WebKit window for human sign-in or visual inspection. | `[tabId]`, `--hide` |

Additional CLI utilities: `health`, `profiles`, `login <profile> [--url <url>]`, `service install|uninstall|status`, `serve [--listen <host:port>] [--max-tabs N] [--idle-ttl <dur>] [--auth-token-file <path>] [--allow-host <names>] [--allow-origin <origins>]`, `skill`, and `mcp-config`.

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

[FSL-1.1-MIT](LICENSE) (Functional Source License, MIT future license). You may use, modify, and redistribute Vapor Browser for any purpose other than a competing commercial product or service. Each release becomes available under MIT two years after it ships.
