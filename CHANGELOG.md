# Changelog

All notable changes to Vapor Browser will be documented in this file.

## 0.4.4

- **Web pages can no longer send a tab to local files.** A page could use `window.open`, a `target="_blank"` link, a plain link or `location` to move its tab to a `file:`, `data:` or `javascript:` URL, and the agent would then read that content through `eval` or `snapshot`. Pages may now only navigate to `http:` and `https:`; blocked attempts show up in `logs`. URLs you open yourself with `open` or `navigate` are unchanged.
- **⌘Q no longer stops the daemon.** Quitting from a sign-in or `show` window hid the windows and stopped the daemon for good, because the LaunchAgent only restarted it after a crash. ⌘Q now hides the windows and the daemon keeps running. The LaunchAgent now restarts the daemon after any exit. Run `vapor-browser service install` again to update an existing LaunchAgent.
- **Updates install silently.** The standalone app downloads updates in the background and installs them once nobody is using it. It waits while any sign-in or `show` window is open or minimized. Once no tab has been used for 5 minutes, it installs and restarts the daemon, which closes any hidden tabs that are still open. The LaunchAgent then runs the new version. A copy bundled inside another app (such as `Vapor.app`) no longer runs its own updater, which could break the containing app's code signature. Opening the app from Finder now starts the installed service instead of printing help and exiting; if it cannot, the reason is written to `~/Library/Logs/vapor-browser.log` and to Console.
- **Windows you are using are not closed to save memory.** The idle reaper and memory-pressure cleanup could close a minimized window or a tab waiting on a sign-in. They now leave those alone. Under a memory warning, only tabs idle longer than `--idle-ttl` are closed (none when `--idle-ttl 0`); only critical memory pressure closes other hidden tabs.
- **Failed `open` no longer leaves a tab behind.** When the first page load fails, or times out before the page arrives, the tab is closed. If the page arrived but was still loading images or scripts at the timeout, the tab is kept and the result carries a `warning`. `login` still shows its window when the page is slow to load.
- **The daemon no longer writes screenshot files.** The `path` argument let any caller write a PNG anywhere the daemon's user can. The daemon now only returns the image. `vapor-browser screenshot --out` still saves the file, and the `vapor-browser mcp` bridge saves `browser_screenshot`'s `path` on the agent's machine.
- **Sturdier HTTP handling.** Chunked request bodies are decoded as they arrive instead of from the start on every packet, the CRLF after each chunk is checked, and `Transfer-Encoding` values other than `chunked` (or alongside `Content-Length`) are refused. More than 64 open connections get a 503, a client has 5 seconds to send its request headers, and a client that stops reading a response is disconnected after 60 seconds.
- **MCP fixes.** `GET /mcp` returns 405 instead of 404, and JSON-RPC parse errors include `"id": null`.

## 0.4.3

- **Web pages can no longer drive the daemon.** Earlier versions answered every request with `Access-Control-Allow-Origin: *` and checked nothing, so a page open in any browser on the same Mac could call `http://127.0.0.1:7846` and operate signed-in profiles. The daemon now refuses any request that carries an `Origin` header, refuses preflights, sends no CORS headers, and refuses a `Host` it does not listen on (DNS rebinding). The decision is made from the request headers, before any body is read. Update if you run 0.4.1 or earlier.
- **A daemon other machines can reach needs a token.** `vapor-browser serve --listen <non-loopback>` now refuses to start without `--auth-token-file <path>` (or `VAPOR_BROWSER_SERVE_TOKEN`); pass `--allow-unauthenticated` to opt out. With a token, every route except `GET /health` needs `Authorization: Bearer <token>`. Clients send `VAPOR_BROWSER_TOKEN`. `service install` accepts the same flags. A token file that other users can read is refused. **If your daemon listens on a Tailscale or LAN address, it will not start after this update until you add a token.**
- **`--allow-host` and `--allow-origin`.** Name extra `Host` values to answer to (a MagicDNS name, for example) and, if you need one, a web origin that may call the daemon. Both default to none; `null` and `*` are refused. A daemon on `0.0.0.0` reached by a LAN address or name needs `--allow-host` for that name.
- **Stricter HTTP parsing.** Requests with no `Host`, a malformed `Host`, duplicate `Host`/`Origin`/`Authorization` headers, bare line breaks in headers, or more than 64 KB of headers are refused. A request that is not complete within 30 seconds gets a 408.
- **`vapor-browser profiles` reports refusals.** It now exits non-zero when the daemon refuses the request.
- **Refused uploads see their answer.** A refused request that is still uploading a body now receives its 401 or 403 instead of a connection reset, and `Expect: 100-continue` is answered as soon as a request is admitted.

## 0.4.2

- **`profiles` no longer crashes a fresh daemon** — Listing profiles before any tab was open read WebKit's persisted data stores before WebKit had initialized, crashing the daemon. Vapor polls `profiles` for status, so the bundled daemon restarted in a loop.

## 0.4.1

- **Keep handoff pages open on return** — Choosing **Return to agent** (`⌘↩`) now resolves every pending handoff waiter while keeping the authenticated page window open, transitioning the footer to an inactive **Returned** badge with an explicit **Hide** (`Esc`) action.
- **Persistent-daemon `login` handoff** — `vapor-browser login` now opens and awaits handoffs inside the persistent `vapor-browser` daemon so authenticated pages remain visible after the CLI command returns.

## 0.4.0

- **License: FSL-1.1-MIT** — Vapor Browser is now licensed under the Functional Source License with an MIT future license. Each release becomes MIT two years after it ships.

## 0.3.0

- Added a cohesive Vapor Town macOS app icon (`Resources/AppIcon.icns`) generated by a zero-dependency CoreGraphics script (`scripts/generate-icon.sh`) and bundled into `VaporBrowser.app` (`CFBundleIconFile = AppIcon`).
- Added a high-legibility native human handoff action footer below the `WKWebView` for `login` and `show` windows (matte Rex charcoal `#1e1f22`, `1pt` hairline, warm terracotta `#e85d2a` status dot, `15pt` semibold instruction text, `profile` + host metadata, and `Cancel` (`Esc`) / `Done` (`⌘↩`) buttons).
- Added `--message "..."` to `vapor-browser login` and `--message "..."` + `--wait` to `vapor-browser show` (plus `DaemonCommand.showWindow` and MCP `browser_show_window`), returning structured JSON `{ "status": "done" | "cancelled", "tabId", "url", "title" }` when awaiting and allowing dynamic footer message updates on already-visible tabs.
- Updated `skills/vapor-browser/SKILL.md` and `vapor-browser skill` with human handoff instructions and concrete `--message` / `--wait` examples.

## 0.2.1

- Added Sparkle 2 automatic updates (`SPUStandardUpdaterController`) for `VaporBrowser.app` when running in daemon mode (`vapor-browser serve`), with embedded `Sparkle.framework`, inside-out code signing, and signed `appcast.xml` feed.
- Added `vapor-browser check-updates` CLI subcommand to inspect version and Sparkle appcast feed status.
- Migrated macOS release pipeline to the shared `hraness/.github/.github/workflows/macos-swiftpm-release.yml@main` workflow with Xcode 16.3+ selection, Developer ID signing, notarization, and stapling.
- Kept `VaporBrowserCore` and `VaporBrowserCoreTests` zero-dependency and Linux-compatible by scoping Sparkle and the macOS executable target under `#if os(macOS)`.
