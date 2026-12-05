<p align="center">
  <a href="https://vapor.town/browser">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://vapor.town/brand/vapor-mark-dark.svg" />
      <source media="(prefers-color-scheme: light)" srcset="https://vapor.town/brand/vapor-mark-light.svg" />
      <img alt="Vapor" src="https://vapor.town/brand/vapor-mark-dark.svg" width="80" height="80" />
    </picture>
  </a>
</p>

<h1 align="center">Vapor Browser</h1>

<p align="center">
  A browser for your coding agents to share. Not your Chrome.
  <br />
  Sign in to a site once. Every agent you run, on any subscription, reuses that sign-in.
  <br />
  When a site needs a human, the agent hands you the window and waits.
  <br /><br />
  <a href="#install">Install</a>
  ·
  <a href="#why-not-a-chrome-profile">Why not Chrome</a>
  ·
  <a href="#connect-an-agent">Agents</a>
  ·
  <a href="#commands">Commands</a>
  ·
  <a href="https://vapor.town/docs/vapor-browser">Docs</a>
  ·
  <a href="https://vapor.town/browser">vapor.town/browser</a>
</p>

<p align="center">
  <img alt="A Vapor Browser window on a two-step verification page. The footer reads: Enter the code from your authenticator, then choose Return to agent. It names the profile (work) and the site, and has Cancel and Return to agent buttons." src="docs/images/handoff-two-factor.png" width="860" />
</p>

Free. Apple silicon Macs, macOS 14 or later. It comes inside [Vapor for Mac](https://github.com/hraness/vapor-mac) and also installs on its own, with any agent that can run a command or speak MCP.

## What it does

- **One sign-in per site, shared by every agent.** Sign-ins live in named profiles such as `work` or `staging`. Claude Code, Codex and anything else you run all use the same profile, at the same time.
- **Sign-ins survive a change of subscription.** A profile belongs to you, not to an agent or an account. When [Vapor](https://vapor.town) moves a session to another Claude or Codex account at a limit, the browser is still signed in.
- **A clear handoff when a site needs you.** For a password, a code or a CAPTCHA, the agent shows the window with a one-line message and waits. You do that step and press **Return to agent**.
- **Nothing of yours is in it.** It is a separate browser. Your own cookies, history, saved passwords and extensions are not there for an agent, or a page an agent visits, to reach.
- **Built for agents to operate.** A page snapshot lists what can be clicked, each with a short reference. A click names the snapshot it was planned against and is refused if the page has changed since.

## Why not a Chrome profile

The usual ways to give an agent a browser all start from Chrome:

| | Your own Chrome | A separate Chrome profile | Vapor Browser |
| --- | --- | --- | --- |
| What the agent can reach | Everything you are signed in to | Only what you sign in to there | Only what you sign in to there |
| Sign in again for each agent | No | Usually: most tools make a profile per tool or per project | No, once per site |
| Two agents at once | They share your tabs | Only if they all attach to one browser you keep running | Yes, each in its own tabs |
| Follows a change of AI subscription | Depends on the tool; a vendor's extension serves that vendor | If every agent uses the same profile | Yes |
| When a site needs a person | Varies by tool | Varies by tool | The agent asks in the window, with a message, and waits |
| Setup | None | A profile to create, launch and keep signed in | One install |

Sources for the Chrome columns: Chrome 136 stopped honouring `--remote-debugging-port` on the default profile because it was being used to steal cookies ([Chrome for Developers](https://developer.chrome.com/blog/remote-debugging-port)), and newer Chrome can connect a tool to your everyday profile again after you approve a dialog; Chrome DevTools MCP's own docs say the agent can reach everything in the browser it is attached to; Playwright MCP's docs say a persistent profile can be used by one browser at a time and that the tool is not a security boundary.

What Vapor Browser does not do: it is WebKit, the engine in Safari, so sites that only work in Chrome will not work, and there are no extensions or DevTools performance traces. Google restricts sign-in inside embedded web views, so a Google sign-in may be refused. A separate browser limits what a hostile page can reach; it does not stop a page from trying to mislead an agent.

## How a handoff looks

<table>
  <tr>
    <td width="50%"><img alt="The agent has opened a sign-in page. The footer says: Sign in to Fernhill once. Agents reuse this profile afterwards." src="docs/images/handoff-sign-in.png" /></td>
    <td width="50%"><img alt="After Return to agent, the footer shows Returned and the page stays open, signed in." src="docs/images/handoff-returned.png" /></td>
  </tr>
  <tr>
    <td><strong>The agent asks.</strong> The footer says what it needs, in which profile and on which site.</td>
    <td><strong>You hand it back.</strong> The agent gets <code>done</code> or <code>cancelled</code>. The page stays open and signed in.</td>
  </tr>
</table>

These images are made by the app's own window code with a sample page: `bash scripts/render-marketing.sh`.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/hraness/vapor-browser/main/scripts/install.sh | sh
```

This installs the signed and notarized `VaporBrowser.app` in `~/Applications`, checks its SHA-256, and links `vapor-browser` into `~/.local/bin`. It needs an Apple silicon Mac with macOS 14 or later, and no Xcode. Pin a version or change the location with `sh -s -- --version <X.Y.Z> --app-dir /Applications --prefix <dir>`.

To build from source instead (Swift 6 toolchain):

```bash
git clone https://github.com/hraness/vapor-browser.git
cd vapor-browser
./scripts/install.sh
```

## Quick start

```bash
# 1. Sign in to a site once, in a profile you name
vapor-browser login work https://console.example.com
#    A window opens. Sign in, then press Return to agent.

# 2. Keep the browser running in the background
vapor-browser service install

# 3. Tell your agents about it
vapor-browser skill          # instructions for terminal agents
vapor-browser mcp-config     # MCP settings for editors and other clients
```

An agent then works like this:

```bash
vapor-browser open https://console.example.com --profile work
vapor-browser snapshot tab_1
vapor-browser click tab_1 @e7 --epoch 1
vapor-browser wait tab_1 --text "Deployed"
vapor-browser show tab_1 --wait --message "Enter the code from your authenticator"
```

Local commands start the browser if it is not running. `vapor-browser service status` shows whether it is up, and `vapor-browser service uninstall` removes the background service.

## Connect an agent

Terminal agents with a shell (Claude Code, Codex, OpenCode, Antigravity) can use the commands directly. `vapor-browser skill` prints or installs [`skills/vapor-browser/SKILL.md`](skills/vapor-browser/SKILL.md), which teaches them how. Editors and remote clients use MCP:

| Agent | Config file | Command |
| --- | --- | --- |
| Claude Code | `.mcp.json` | `vapor-browser mcp-config --agent claude` |
| Codex CLI | `~/.codex/config.toml` | `vapor-browser mcp-config --agent codex` |
| Antigravity | `~/.gemini/antigravity/mcp_config.json` | `vapor-browser mcp-config --agent antigravity` |
| OpenCode | `opencode.json` | `vapor-browser mcp-config --agent opencode` |
| Cursor | `.cursor/mcp.json` | `vapor-browser mcp-config --agent cursor` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` | `vapor-browser mcp-config --agent windsurf` |
| Zed | `~/.config/zed/settings.json` | `vapor-browser mcp-config --agent zed` |
| Goose | `~/.config/goose/config.yaml` | `vapor-browser mcp-config --agent goose` |
| Anything else | `mcp.json` | `vapor-browser mcp-config --agent generic --url http://127.0.0.1:7846` |

Add `--json` for machine-readable output, or leave out `--agent` to print them all. Local MCP clients run `vapor-browser mcp`, which talks to the running browser; `--standalone` runs one in-process instead.

## The browser service

`vapor-browser serve` listens on `127.0.0.1:7846`:

- `POST /mcp`: MCP over Streamable HTTP (JSON-RPC 2.0)
- `POST /rpc`: what the CLI uses
- `GET /health`: is it up
- `GET /profiles`: the profiles that exist

It keeps at most 16 tabs open (the least recently used closes first), closes tabs idle for 30 minutes, and sheds tabs when macOS is short of memory. Change these with `--max-tabs` and `--idle-ttl`. Change the address with `--listen <host:port>` or `VAPOR_BROWSER_URL`.

### Who can call it

A request to the service can act as you on the sites in its profiles, so it is strict about who sends one. These rules are in 0.4.3 and later; a service that was already running before an update keeps the old version until `vapor-browser service install`, or until you log out and back in.

- **Web pages cannot.** Any request with an `Origin` header is refused before its body is read, preflights are refused, and no CORS headers are sent. A page open in Safari or Chrome on the same Mac cannot operate your profiles. `--allow-origin http://localhost:6274` admits one specific origin if you need a browser-based MCP client.
- **Rebound hostnames cannot.** The `Host` header must be a loopback name, the `--listen` host, or a name passed with `--allow-host`.
- **Other machines need a token.** The service will not listen on a non-loopback address without `--auth-token-file <path>` (or `VAPOR_BROWSER_SERVE_TOKEN`). The file must be readable only by you (`chmod 600`). `--allow-unauthenticated` overrides this for a network you fully control; anything that can reach the port can then drive every signed-in profile.
- **Local programs can.** On `127.0.0.1` the service trusts programs on this Mac, like any local developer tool. Add `--auth-token-file` to require a token from them as well.

### From another machine

Run the service on your Mac and reach it from a Linux box, a cloud VM or another Mac.

Over an SSH or [Rex](https://www.superlogical.com/rex) port forward, nothing else changes:

```bash
rex forward 7846:127.0.0.1:7846     # or: ssh -N -L 7846:127.0.0.1:7846 you@your-mac
export VAPOR_BROWSER_URL=http://127.0.0.1:7846
```

Over Tailscale, every device on the tailnet can reach the address, so a token is required:

```bash
mkdir -p ~/.config/vapor-browser
(umask 077; openssl rand -hex 24 > ~/.config/vapor-browser/token)
vapor-browser serve --listen <tailscale-ip>:7846 --auth-token-file ~/.config/vapor-browser/token
```

On the other machine, give MCP clients `http://<tailscale-ip>:7846/mcp` with the header `Authorization: Bearer <token>`, or set `VAPOR_BROWSER_URL` and `VAPOR_BROWSER_TOKEN` for the CLI. Add `--allow-host <name>` to use a MagicDNS name. `vapor-browser service install` takes the same flags. The connection is plain HTTP; Tailscale encrypts it in transit.

## Commands

The commands that act on a page are also MCP tools, over stdio (`vapor-browser mcp`) and Streamable HTTP (`POST /mcp`). The MCP Tool column shows which.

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
bash scripts/render-marketing.sh   # regenerate docs/images from the real window code
```

`AGENTS.md` has the rules for changes, the handoff journey and the release steps.

## The rest of Vapor

- **[vapor.town](https://vapor.town)**: what Vapor is, with docs
- **[vapor](https://github.com/hraness/vapor)**: the CLI that starts agents on the subscription with the most room and switches at a limit
- **[vapor-mac](https://github.com/hraness/vapor-mac)**: the menu bar app; it lists the tabs your agents have open here
- **[vapor-plugin-claude-reset](https://github.com/hraness/vapor-plugin-claude-reset)**: claims Claude's free resets, using the same kind of separate sign-in

## License

[FSL-1.1-MIT](LICENSE) (Functional Source License, MIT future license). You may use, modify, and redistribute Vapor Browser for any purpose other than a competing commercial product or service. Each release becomes available under MIT two years after it ships.
