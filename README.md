# vapor-browser

Standalone, agent-agnostic macOS `WKWebView` browser daemon & MCP server that lets all of your coding agents share persistent, isolated browser profiles across sessions and subscription rotations.

Works with **Claude Code**, **Codex**, **Antigravity**, **OpenCode**, **Cursor**, **Windsurf**, **Zed**, **Goose**, and any MCP-compatible client—locally on macOS or remotely from Linux via `rex forward` or Tailscale.

## Why `vapor-browser`?

- **Persistent profiles that survive account rotations:** Cookies, localStorage, and authenticated sessions live in named, isolated `WKWebsiteDataStore` profiles (`work`, `personal`, `staging`, …). When an agent rotates subscriptions (e.g., via [Vapor](https://github.com/hraness/vapor)) or you switch between Claude Code, Codex, and Antigravity, your browser logins stay intact.
- **Native macOS `WKWebView`—no Chrome driver hacks:** Uses WebKit directly without attaching CDP/remote debugging to your personal Chrome profile or fighting extension permission popups.
- **Deterministic ref-based `@eN` snapshots:** Agents inspect pages via compact accessibility/DOM snapshots assigning stable refs (`@e1`, `@e2`, …) tied to a monotonically increasing per-tab epoch. Any navigation or new snapshot invalidates old refs so agents never click stale elements.
- **Human-in-the-loop `login <profile>` handoff:** Run `vapor-browser login <profile>` to open a visible macOS window backed by that profile's persistent data store. Complete SSO, passkeys, 2FA, or CAPTCHAs yourself, close the window, and let agents resume with the authenticated session.
- **Remote Linux support:** Run the `WKWebView` daemon on a Mac and connect from remote Linux devboxes over `rex forward` or Tailscale.
- **Formally verified session protocol:** Core multi-profile tab isolation and ref-epoch invariants are specified in TLA+ (`specs/BrowserSession.tla`), verified with TLC, and checked against runtime/DST traces with `specs/validate_trace.py`.

## Installation

### Build & install from source (macOS 14+)

```bash
git clone https://github.com/hraness/vapor-browser.git
cd vapor-browser
./scripts/install.sh
```

Installs the release binary to `~/.local/bin/vapor-browser` (override with `--prefix <dir>` or `INSTALL_DIR`).

To also register the optional Vapor plugin manifest at `~/.config/vapor/plugins/browser/plugin.toml`:

```bash
./scripts/install.sh --vapor-plugin
```

## Quick Start

1. **Authenticate a persistent profile (human handoff):**

   ```bash
   vapor-browser login work --url https://github.com
   ```

2. **Start the shared browser daemon:**

   ```bash
   vapor-browser daemon
   ```

3. **Connect your coding agents via MCP:**

   Print ready-to-paste MCP config snippets for Claude Code, Codex, Antigravity, OpenCode, Cursor, Windsurf, Zed, and Goose:

   ```bash
   vapor-browser mcp-config
   ```

   Or point any MCP client directly at:

   ```bash
   vapor-browser mcp
   ```

4. **Use from remote Linux machines (`rex forward` / Tailscale):**

   Run `vapor-browser daemon` on your Mac and forward its HTTP/RPC port to your Linux host with `rex forward` or over Tailscale, then point your remote MCP client at the forwarded daemon URL.

## Protocol & Formal Verification

`vapor-browser` models its multi-profile tab lifecycle and ref-epoch safety rules in TLA+ ([`specs/BrowserSession.tla`](specs/BrowserSession.tla)):

| Invariant / Property | Guarantee |
| --- | --- |
| `ProfileIsolation` / `ProfileIsolationStep` | A tab's bound profile never changes once opened, and open/closed tab sets are strictly disjoint. |
| `MonotonicEpoch` | A tab's epoch strictly increases on every `Navigate` and `Snapshot` and never regresses. |
| `NoStaleRefAction` | `ActOnRef` succeeds iff the tab is open, `expectedEpoch` equals the current `tabEpoch`, and the ref exists in the latest snapshot. |
| `ClosedTabImmutable` | Closed tabs hold no active refs and cannot be reopened, navigated, snapshotted, or acted upon. |

Run the trace validator self-test and (when Java + `tla2tools.jar` are available) TLC model checking:

```bash
bash specs/check.sh
```

Validate a recorded JSONL session trace from a deterministic simulation or daemon run:

```bash
python3 specs/validate_trace.py path/to/trace.jsonl
```

## Development

```bash
swift build
swift test
bash specs/check.sh
```

## License

MIT — see [LICENSE](LICENSE).
