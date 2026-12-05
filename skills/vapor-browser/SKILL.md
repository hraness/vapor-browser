---
name: vapor-browser
description: Drive persistent, isolated macOS WKWebView browser profiles via the `vapor-browser` CLI (prefer over raw MCP in terminal agents).
---

# vapor-browser (CLI-First)

Prefer the `vapor-browser` CLI over raw MCP in terminal coding agents (Claude Code, Codex, OpenCode, Antigravity): 4×–10× fewer tokens and zero tool-schema tax. The daemon auto-starts locally on `127.0.0.1:7846` (set `VAPOR_BROWSER_URL` for a remote daemon over `rex forward` or Tailscale).

## Core Loop

1. **Open / navigate** (profiles isolate cookies & storage: `default`, `work`, `staging`, `claude:<id>`; add `--ephemeral` for a non-persistent clean-room tab):
   ```bash
   vapor-browser open https://example.com --profile work
   vapor-browser open https://example.com --ephemeral
   vapor-browser navigate <tabId> https://example.com/dashboard
   vapor-browser back <tabId>      # or: vapor-browser reload <tabId>
   ```
2. **Wait for SPA / async UI** before snapshotting (`--timeout` is in seconds):
   ```bash
   vapor-browser wait <tabId> --selector "[data-ready]" --timeout 10
   vapor-browser wait <tabId> --text "Dashboard"
   ```
3. **Snapshot** compact interactive refs (`@e1`, `@e2`, …) + monotonic `epoch` (use `--out` for large pages):
   ```bash
   vapor-browser snapshot <tabId> --selector "main" --max-elements 150
   ```
4. **Act** with `@eN` + `--epoch <N>` (stale epochs fail closed—re-snapshot after navigation or DOM shifts):
   ```bash
   vapor-browser click <tabId> @e3 --epoch <N>
   vapor-browser type <tabId> @e5 "query" --epoch <N> --submit
   vapor-browser press <tabId> Escape
   ```
5. **Diagnose** console errors, uncaught exceptions, or failed requests when something breaks:
   ```bash
   vapor-browser logs <tabId> [--clear]
   ```

## Vision Escape Hatch (`<canvas>` / Custom Widgets)
When DOM refs are missing or insufficient, capture an annotated screenshot and click by coordinates:
```bash
vapor-browser screenshot <tabId> --annotate --out /tmp/page.png
vapor-browser click <tabId> --xy 420 260
```

## Human Handoff (SSO, 2FA, Passkeys, CAPTCHAs)
Never type credentials or bypass CAPTCHAs—open the native WebKit window for the human.
Whenever handing off a login, 2FA, CAPTCHA, or visual check to the human, **ALWAYS** pass `--message "<clear, specific 1-sentence instruction telling the human exactly what to do and what account to use>"` (and `--wait` on `show` when waiting for human completion):
```bash
vapor-browser login work https://dash.cloudflare.com --message "Sign in to your account, then choose Return to agent"
vapor-browser show <tabId> --message "Complete two-factor verification, then choose Return to agent" --wait
vapor-browser show <tabId> --hide   # conceal without closing the tab
```
`login` and `show --wait` display a high-legibility action footer (`Return to agent` / `Cancel`) below the page and return structured JSON `{ "status": "done" | "cancelled", "tabId": "...", "url": "...", "title": "..." }`. Return to agent completes the wait and leaves the page open with inactive Returned and Hide controls. Cancel or closing an active handoff hides it and returns cancelled. Calling `show` again starts a fresh handoff or updates the current instructions.

## Daemon & Packaging
- Installed via `./scripts/install.sh` as `~/Applications/VaporBrowser.app` (`town.vapor.browser`) with `~/.local/bin/vapor-browser` symlinked to its executable (keeps `WKWebsiteDataStore`, Passkeys, and AutoFill stable).
- Manage the background macOS `LaunchAgent`: `vapor-browser service install | status | uninstall`.
- Tune tab lifecycle manually: `vapor-browser serve --max-tabs 16 --idle-ttl 30m` (idle reaper, LRU tab cap, and macOS memory-pressure eviction).

## Tips
- Reuse open tabs with `vapor-browser tabs [--profile <name>]`; clean up with `vapor-browser close <tabId>`.
- Use `vapor-browser eval <tabId> "<js>"` for targeted read-only DOM extraction when a snapshot is overkill.
