---
name: vapor-browser
description: Drive persistent, isolated macOS WKWebView browser profiles via the `vapor-browser` CLI (prefer over raw MCP in terminal agents).
---

# vapor-browser (CLI-First)

Prefer the `vapor-browser` CLI over raw MCP in terminal coding agents (Claude Code, Codex, OpenCode, Antigravity): 4×–10× fewer tokens and zero tool-schema tax. The daemon auto-starts locally on `127.0.0.1:7846` (set `VAPOR_BROWSER_URL` for a remote daemon over `rex forward` or Tailscale).

## Core Loop

1. **Open / navigate** (profiles isolate cookies & storage: `default`, `work`, `staging`, `claude:<id>`):
   ```bash
   vapor-browser open https://example.com --profile work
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
Never type credentials or bypass CAPTCHAs—open the native WebKit window for the user:
```bash
vapor-browser login <profile> --url https://example.com/login
vapor-browser show <tabId>   # reveal an existing tab; --hide to conceal
```

## Tips
- Reuse open tabs with `vapor-browser tabs [--profile <name>]`; clean up with `vapor-browser close <tabId>`.
- Use `vapor-browser eval <tabId> "<js>"` for targeted read-only DOM extraction when a snapshot is overkill.
