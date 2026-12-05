import AppKit
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif
import VaporBrowserCore
import VaporBrowserUI
import WebKit

private let appVersion = VaporBrowserVersion.current
private let defaultDaemonURL = ProcessInfo.processInfo.environment["VAPOR_BROWSER_URL"]
    ?? "http://\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

// MARK: - Usage & Help

private func printHelp() {
    let text = """
    vapor-browser v\(appVersion) — Native macOS WKWebView browser daemon & MCP server

    USAGE:
      vapor-browser <command> [options]

    DAEMON & MCP COMMANDS:
      serve [--listen host:port] [--max-tabs <N>] [--idle-ttl <dur>]
                                            Start the background WKWebView daemon (default: 127.0.0.1:7846, 16 tabs, 30m idle TTL)
            [--auth-token-file <path>]      Require "Authorization: Bearer <token>", read from a file
                                            (env: VAPOR_BROWSER_SERVE_TOKEN). Required when --listen
                                            is not a loopback address.
            [--allow-unauthenticated]       Listen on a non-loopback address with no token
            [--allow-host <name,...>]       Extra Host names to answer to, e.g. a MagicDNS name
            [--allow-origin <origin,...>]   Web origins allowed to call the daemon (default: none)
      service <install|uninstall|status>    Manage the macOS LaunchAgent (town.vapor.browser)
      mcp [--url <url>] [--standalone]      Run stdio MCP server (proxies to daemon or runs in-process)
      login <profile> [url] [--daemon-url <url>] [--message "..."]
                                            Sign in through the persistent Browser host; Return to agent keeps the page open
      skill                                 Print concise agent skill instructions (SKILL.md)
      check-updates                         Show version and Sparkle automatic update feed status
      mcp-config [--agent <name>] [--binary <path>] [--url <url>] [--json]
                                            Print ready-to-paste MCP config for coding agents
                                            Agents: claude, codex, antigravity, opencode, cursor,
                                                    windsurf, zed, goose, generic, all

    BROWSER CLI COMMANDS (talk to running daemon via --url or VAPOR_BROWSER_URL; auto-starts local daemon):
      health                                Check daemon health
      profiles                              List known profiles and WKWebsiteDataStore UUIDs
      tabs [--profile <name>]               List open tabs
      open [url] [--profile <name> | --ephemeral]
                                            Open a new tab (default: about:blank, profile: default)
      navigate <tabId> <url>                Navigate an open tab (increments snapshot epoch)
      snapshot <tabId> [--selector <css>] [--max-elements <N>] [--out <file>] [--json]
                                            Capture compact interactive element tree (@e1, @e2, ...)
      click <tabId> (<ref> --epoch <N> | --xy <x> <y>)
                                            Click an element ref at snapshot epoch N or viewport coords
      type <tabId> <ref> <text> --epoch <N> [--submit]
                                            Type text into an element ref at snapshot epoch N
      press <tabId> <key>                   Dispatch a keyboard key press (e.g. Enter, Escape, Tab)
      wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>]
                                            Wait until a selector and/or text appears (default timeout: 10s)
      back <tabId>                          Navigate backward in tab history
      reload <tabId>                        Reload the current page
      logs <tabId> [--clear]                Read passive diagnostic logs (console/page/network/dialog)
      eval <tabId> <expression>             Evaluate JavaScript inside a tab
      screenshot <tabId> [--out <file> | --path <file>] [--annotate]
                                            Capture a PNG screenshot of a tab (optionally with @eN badges)
      close <tabId>                         Close an open tab
      show [tabId] [--message "..."] [--wait] [--hide]
                                            Show/hide a handoff window; Return to agent resumes the wait and keeps the page open

    GLOBAL OPTIONS:
      --url <http://host:port>              Daemon URL (env: VAPOR_BROWSER_URL, default: http://127.0.0.1:7846)
      VAPOR_BROWSER_TOKEN                   Bearer token sent to a daemon that requires one
      -h, --help                            Show this help message
      -v, --version                         Show version
    """
    print(text)
}

// MARK: - Argument Parsing Helpers

private func flagValue(_ name: String, in args: [String]) -> String? {
    for i in 0..<args.count {
        if args[i] == name, i + 1 < args.count {
            return args[i + 1]
        }
        let prefix = "\(name)="
        if args[i].hasPrefix(prefix) {
            return String(args[i].dropFirst(prefix.count))
        }
    }
    return nil
}

private func hasFlag(_ names: [String], in args: [String]) -> Bool {
    args.contains { arg in names.contains(arg) }
}

private func positionalArgs(in args: [String], valueFlags: Set<String>) -> [String] {
    var result: [String] = []
    var i = 0
    while i < args.count {
        let arg = args[i]
        if valueFlags.contains(arg) {
            i += 2
            continue
        }
        if valueFlags.contains(where: { arg.hasPrefix("\($0)=") }) {
            i += 1
            continue
        }
        if arg.hasPrefix("-") {
            i += 1
            continue
        }
        result.append(arg)
        i += 1
    }
    return result
}

// MARK: - macOS Standard Edit/App Menus (enables Cmd+C/V/A/Q in WKWebView)

@MainActor
private func installStandardMenus() {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu()
    // ⌘Q reaches `DaemonAppDelegate.applicationShouldTerminate`, which hides the windows and
    // keeps the daemon serving: agents and other windows depend on it.
    appMenu.addItem(
        withTitle: "Close Vapor Browser Windows",
        action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q"
    )
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    NSApp.mainMenu = mainMenu
}

// MARK: - Quit Handling

/// Keeps a person's Quit (⌘Q, Dock) from stopping the daemon: windows are hidden instead.
/// launchd and signal shutdowns, logout/restart, and Sparkle's relaunch still terminate.
@MainActor
final class DaemonAppDelegate: NSObject, NSApplicationDelegate {
    var allowTermination = false
    var hideWindows: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowTermination || Self.isSystemQuit() {
            return .terminateNow
        }
        logStderr("Quit requested from a window; hiding windows and keeping the daemon running.")
        hideWindows?()
        return .terminateCancel
    }

    /// Logout, restart and shutdown send a quit Apple Event carrying a reason; refusing those would
    /// block the person's logout.
    private static func isSystemQuit() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass,
              event.eventID == kAEQuitApplication
        else {
            return false
        }
        return event.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }
}

#if canImport(Sparkle)
/// Installs downloaded updates without dialogs. ⌘Q no longer quits the daemon, so waiting for a
/// quit could wait forever: once an update is ready, it is installed as soon as the daemon is idle
/// (no window in use, no handoff, nothing in flight, no recent agent activity), checked every
/// minute. Sparkle then quits the daemon, replaces the bundle and relaunches it; the relaunch
/// restarts the LaunchAgent so launchd runs the new bundle (see `NoArgumentLaunch`).
@MainActor
final class DaemonUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    weak var appDelegate: DaemonAppDelegate?
    /// Whether restarting the daemon now would interrupt anyone. Set once the engine exists.
    var isIdle: (() -> Bool)?
    private var pendingInstall: (() -> Void)?
    private var retryTimer: Timer?
    static let retryInterval: TimeInterval = 60

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        let install = UncheckedSendableBlock(immediateInstallHandler)
        MainActor.assumeIsolated {
            logStderr("Update \(version) is ready; installing when the daemon is idle.")
            self.pendingInstall = install.block
            self.installIfIdle()
        }
        return true
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated {
            appDelegate?.allowTermination = true
        }
    }

    private func installIfIdle() {
        guard let install = pendingInstall else { return }
        if isIdle?() == true {
            retryTimer?.invalidate()
            retryTimer = nil
            pendingInstall = nil
            logStderr("Installing the downloaded update and relaunching.")
            appDelegate?.allowTermination = true
            install()
            return
        }
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installIfIdle() }
        }
    }
}

private struct UncheckedSendableBlock: @unchecked Sendable {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}
#endif

// MARK: - Signal Handling

private final class SignalHolder: @unchecked Sendable {
    var sources: [DispatchSourceSignal] = []
}

private let signalHolder = SignalHolder()

private func installShutdownSignals(_ handler: @escaping @Sendable () -> Void) {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler(handler: handler)
        source.resume()
        signalHolder.sources.append(source)
    }
}

// MARK: - Commands: serve, login, mcp, mcp-config

struct ServeTokenProblem: Error {
    let message: String
}

/// The token a daemon requires, from `--auth-token-file <path>` or `VAPOR_BROWSER_SERVE_TOKEN`.
/// It is never taken from the command line, where `ps` would show it, and a flag or variable that
/// is present but empty is an error rather than a daemon with no token.
func resolveServeToken(args: [String], environment: [String: String]) -> Result<String?, ServeTokenProblem> {
    if args.contains(where: { $0 == "--auth-token" || $0.hasPrefix("--auth-token=") }) {
        return .failure(ServeTokenProblem(message: "--auth-token is not accepted: other users can read command lines. Put the token in a file and pass --auth-token-file <path>."))
    }
    if args.contains("--auth-token-file") || args.contains(where: { $0.hasPrefix("--auth-token-file=") }) {
        guard let path = flagValue("--auth-token-file", in: args), !path.isEmpty else {
            return .failure(ServeTokenProblem(message: "--auth-token-file needs a path."))
        }
        let expanded = (path as NSString).expandingTildeInPath
        guard let contents = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            return .failure(ServeTokenProblem(message: "Cannot read the token file '\(path)'."))
        }
        var info = stat()
        if stat(expanded, &info) == 0, info.st_mode & (S_IRWXG | S_IRWXO) != 0 {
            return .failure(ServeTokenProblem(message: "The token file '\(path)' can be read by other users. Run: chmod 600 \(path)"))
        }
        let token = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 16 else {
            return .failure(ServeTokenProblem(message: "The token in '\(path)' is empty or shorter than 16 characters."))
        }
        return .success(token)
    }
    if let raw = environment["VAPOR_BROWSER_SERVE_TOKEN"] {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 16 else {
            return .failure(ServeTokenProblem(message: "VAPOR_BROWSER_SERVE_TOKEN is set but empty or shorter than 16 characters."))
        }
        return .success(token)
    }
    return .success(nil)
}

@MainActor
private func runServe(args: [String]) -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    let rawListen = flagValue("--listen", in: args)
        ?? environment["VAPOR_BROWSER_URL"]
        ?? "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

    guard let parsed = parseListenAddress(rawListen) else {
        logStderr("Invalid --listen address '\(rawListen)'. Expected host:port (e.g. 127.0.0.1:7846).")
        return 2
    }

    let maxTabs: Int
    if let rawMaxTabs = flagValue("--max-tabs", in: args) {
        guard let parsedMax = Int(rawMaxTabs), parsedMax >= 1 else {
            logStderr("Invalid --max-tabs value '\(rawMaxTabs)' (expected integer >= 1).")
            return 2
        }
        maxTabs = parsedMax
    } else {
        maxTabs = TabReaperPolicy.defaultMaxTabs
    }

    let rawIdleTTL = flagValue("--idle-ttl", in: args) ?? "30m"
    guard let idleTTLMs = TabReaperPolicy.parseDurationMs(rawIdleTTL) else {
        logStderr("Invalid --idle-ttl value '\(rawIdleTTL)'. Expected duration like '30m', '2h', '60s', or '0' to disable.")
        return 2
    }

    // Who may call the daemon. Every mistake here fails closed: the daemon does not start.
    let allowedOrigins = RequestAdmission.parseList(
        flagValue("--allow-origin", in: args) ?? environment["VAPOR_BROWSER_ALLOWED_ORIGINS"]
    )
    let badOrigins = RequestAdmission.invalidOrigins(in: allowedOrigins)
    guard badOrigins.isEmpty else {
        logStderr("Invalid --allow-origin value(s): \(badOrigins.joined(separator: ", ")). Expected http(s)://host[:port]; 'null' and '*' are never accepted.")
        return 2
    }
    let serveToken: String?
    switch resolveServeToken(args: args, environment: environment) {
    case .success(let token):
        serveToken = token
    case .failure(let problem):
        logStderr(problem.message)
        return 2
    }
    let admission = RequestAdmission(
        listenHost: parsed.host,
        allowedHosts: RequestAdmission.parseList(
            flagValue("--allow-host", in: args) ?? environment["VAPOR_BROWSER_ALLOWED_HOSTS"]
        ),
        allowedOrigins: allowedOrigins,
        authToken: serveToken
    )
    if !admission.isLoopbackOnly, admission.authToken == nil, !hasFlag(["--allow-unauthenticated"], in: args) {
        logStderr(
            "Refusing to listen on \(parsed.host) without a token: anything that can reach that address could drive every signed-in profile. Pass --auth-token-file <path>, or --allow-unauthenticated if the network itself is the boundary."
        )
        return 2
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let appDelegate = DaemonAppDelegate()
    app.delegate = appDelegate
    installStandardMenus()

    #if canImport(Sparkle)
    var sparkleUpdaterController: SPUStandardUpdaterController?
    let updaterDelegate = DaemonUpdaterDelegate()
    updaterDelegate.appDelegate = appDelegate
    let bundlePath = Bundle.main.bundleURL.path
    if BundlePlacement.isEmbeddedInAnotherApp(bundlePath: bundlePath) {
        // The containing app updates this copy; a self-update would break its code signature.
        logStderr("Sparkle disabled: this copy is bundled inside another app, which updates it.")
    } else if BundlePlacement.allowsSelfUpdate(bundlePath: bundlePath, hasBundleIdentifier: Bundle.main.bundleIdentifier != nil) {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: updaterDelegate,
            userDriverDelegate: nil
        )
        // A background daemon must not show update dialogs: download silently and install when
        // the daemon next quits; launchd (KeepAlive) starts the new version.
        controller.updater.automaticallyChecksForUpdates = true
        controller.updater.automaticallyDownloadsUpdates = true
        controller.startUpdater()
        sparkleUpdaterController = controller
        let feedURL = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "(unset)"
        logStderr("Sparkle automatic updater initialized (feed: \(feedURL); installs silently when idle).")
    }
    #endif

    let reaperPolicy = TabReaperPolicy(maxTabs: maxTabs, idleTTLMs: idleTTLMs)
    let engine = WebKitEngine(reaperPolicy: reaperPolicy)
    appDelegate.hideWindows = { [weak engine] in engine?.hideAllWindowsForQuit() }
    #if canImport(Sparkle)
    updaterDelegate.isIdle = { [weak engine] in
        engine?.isIdleForUpdate(quietMs: UpdateInstallGate.defaultQuietMs) ?? true
    }
    #endif
    engine.startReaper()
    engine.startMemoryPressureMonitor()

    let dispatcher = McpDispatcher(engine: engine)
    let server = VaporHttpServer(
        host: parsed.host,
        port: parsed.port,
        dispatcher: dispatcher,
        profilesProvider: {
            await engine.profilesSummary()
        },
        admission: admission
    )

    do {
        try server.start()
    } catch {
        engine.stopBackgroundMonitors()
        logStderr("Failed to start HTTP server: \(error.localizedDescription)")
        return 1
    }

    installShutdownSignals {
        logStderr("Shutting down vapor-browser daemon...")
        server.stop()
        DispatchQueue.main.async {
            engine.stopBackgroundMonitors()
            appDelegate.allowTermination = true
            NSApp.terminate(nil)
        }
    }

    app.run()
    #if canImport(Sparkle)
    _ = sparkleUpdaterController
    _ = updaterDelegate
    #endif
    _ = appDelegate
    return 0
}

@MainActor
private func runLogin(args: [String]) -> Int32 {
    let pos = positionalArgs(in: args, valueFlags: ["--url", "--daemon-url", "--message"])
    guard let rawProfile = pos.first else {
        logStderr("Usage: vapor-browser login <profile> [url] [--daemon-url <url>] [--message \"...\"]")
        return 2
    }

    let profile: String
    do {
        profile = try StoreId.normalizeProfile(rawProfile)
    } catch {
        logStderr(error.localizedDescription)
        return 2
    }

    let resolved = LoginHandoff.resolveTargets(
        positionalURL: pos.count > 1 ? pos[1] : nil,
        urlFlag: flagValue("--url", in: args),
        daemonURLFlag: flagValue("--daemon-url", in: args),
        defaultDaemonURL: defaultDaemonURL
    )
    let rawURL = resolved.pageURL
    let daemonURL = resolved.daemonURL
    let targetURL: URL
    if rawURL.contains("://") || rawURL.hasPrefix("about:") || rawURL.hasPrefix("file:") {
        guard let parsed = URL(string: rawURL) else {
            logStderr("Invalid URL: '\(rawURL)'")
            return 2
        }
        targetURL = parsed
    } else {
        guard let parsed = URL(string: "https://\(rawURL)") else {
            logStderr("Invalid URL: '\(rawURL)'")
            return 2
        }
        targetURL = parsed
    }

    let rawMessage = flagValue("--message", in: args)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let handoffMessage = (rawMessage?.isEmpty == false) ? rawMessage! : HandoffDefaults.loginMessage

    logStderr("Opening login in the persistent Browser daemon for profile '\(profile)'.")
    logStderr("Choose Return to agent when sign-in is complete; the page will stay open.")
    switch LoginHandoff.run(profile: profile, url: targetURL.absoluteString, message: handoffMessage, request: { command, timeout in
        sendDaemonRPC(daemonURL: daemonURL, command: command, timeoutSeconds: timeout)
    }) {
    case .success(let result):
        printPrettyJSON(result)
        return 0
    case .failure(let error):
        logStderr(error.localizedDescription)
        return 1
    }
}

private func runMcpConfig(args: [String]) -> Int32 {
    let agentArg = (flagValue("--agent", in: args) ?? "all").lowercased()
    let binaryPath = flagValue("--binary", in: args) ?? AgentConfigGenerator.defaultBinaryPath
    let daemonURL = flagValue("--url", in: args) ?? defaultDaemonURL
    let asJSON = hasFlag(["--json"], in: args)

    let outputs: [AgentConfigOutput]
    if agentArg == "all" {
        outputs = AgentConfigGenerator.generateAll(binaryPath: binaryPath, daemonURL: daemonURL)
    } else if let target = AgentTarget(rawValue: agentArg) {
        outputs = [AgentConfigGenerator.generate(for: target, binaryPath: binaryPath, daemonURL: daemonURL)]
    } else {
        let valid = AgentTarget.allCases.map(\.rawValue).joined(separator: ", ")
        logStderr("Unknown agent '\(agentArg)'. Valid targets: \(valid), all")
        return 2
    }

    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = outputs.count == 1
                ? try encoder.encode(outputs[0])
                : try encoder.encode(outputs)
            print(String(decoding: data, as: UTF8.self))
            return 0
        } catch {
            logStderr("Failed to encode JSON: \(error.localizedDescription)")
            return 1
        }
    }

    for (idx, out) in outputs.enumerated() {
        if idx > 0 {
            print("")
        }
        print("# \(out.displayName) (\(out.configPath))")
        if let cli = out.cliCommand {
            print("# CLI: \(cli)")
        }
        print(out.snippet)
        print("# Note: \(out.notes)")
    }
    return 0
}

// MARK: - Local Daemon Auto-Start

/// Returns true iff `daemonURL` points to the local loopback default daemon
/// (`http://127.0.0.1:7846` or `http://localhost:7846`, with optional trailing `/` or `/mcp`).
func isLocalDefaultDaemonURL(_ daemonURL: String) -> Bool {
    var trimmed = daemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix("/") {
        trimmed.removeLast()
    }
    if trimmed.hasSuffix("/mcp") {
        trimmed = String(trimmed.dropLast(4))
    }
    guard let url = URL(string: trimmed),
          url.scheme?.lowercased() == "http",
          let host = url.host?.lowercased(),
          host == "127.0.0.1" || host == "localhost"
    else {
        return false
    }
    let port = url.port ?? 80
    return port == Int(VaporHttpServer.defaultPort)
}

private func isDaemonHealthy(baseURL: String, timeoutSeconds: TimeInterval = 0.3) -> Bool {
    let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    guard let url = URL(string: "\(base)/health") else { return false }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.timeoutInterval = timeoutSeconds

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSeconds
    config.timeoutIntervalForResource = timeoutSeconds + 0.1
    let session = URLSession(configuration: config)

    let semaphore = DispatchSemaphore(value: 0)
    final class BoolBox: @unchecked Sendable {
        var ok = false
    }
    let box = BoolBox()

    let task = session.dataTask(with: request) { _, response, error in
        if error == nil, let http = response as? HTTPURLResponse, http.statusCode == 200 {
            box.ok = true
        }
        semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + timeoutSeconds + 0.2)
    session.invalidateAndCancel()
    return box.ok
}

private func resolveCurrentExecutableURL() -> URL {
    if let path = Bundle.main.executablePath, !path.isEmpty {
        return URL(fileURLWithPath: path)
    }
    let arg0 = ProcessInfo.processInfo.arguments.first ?? CommandLine.arguments[0]
    if arg0.hasPrefix("/") {
        return URL(fileURLWithPath: arg0)
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(arg0)
        .standardizedFileURL
}

/// Ensures the local `vapor-browser serve` daemon is running when `daemonURL` points to
/// local loopback (`127.0.0.1:7846` or `localhost:7846`). Never spawns for remote URLs.
func ensureLocalDaemonRunning(daemonURL: String) {
    var base = daemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
    while base.hasSuffix("/") {
        base.removeLast()
    }
    if base.hasSuffix("/mcp") {
        base = String(base.dropLast(4))
    }

    guard isLocalDefaultDaemonURL(base) else {
        return
    }

    if isDaemonHealthy(baseURL: base, timeoutSeconds: 0.3) {
        return
    }

    let process = Process()
    process.executableURL = resolveCurrentExecutableURL()
    process.arguments = ["serve", "--listen", "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        logStderr("Failed to auto-start local daemon: \(error.localizedDescription)")
        return
    }

    // Poll /health every 100ms up to 2.5s.
    for _ in 0..<25 {
        Thread.sleep(forTimeInterval: 0.1)
        if isDaemonHealthy(baseURL: base, timeoutSeconds: 0.3) {
            return
        }
    }
}

// MARK: - Daemon HTTP Client for Direct CLI Commands

/// Bearer token a client presents to a daemon that requires one (env: `VAPOR_BROWSER_TOKEN`).
func daemonAuthToken() -> String? {
    let token = ProcessInfo.processInfo.environment["VAPOR_BROWSER_TOKEN"]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return (token?.isEmpty ?? true) ? nil : token
}

private func sendHTTPRequest(
    urlString: String,
    method: String,
    body: Data? = nil,
    timeoutSeconds: TimeInterval = 30
) -> Result<(Int, Data), Error> {
    guard let url = URL(string: urlString) else {
        return .failure(NSError(domain: "CLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL: \(urlString)"]))
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = timeoutSeconds
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    // `/health` never needs the token, so it is not sent there.
    if url.path != "/health", let token = daemonAuthToken() {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
    }

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSeconds
    config.timeoutIntervalForResource = max(60, timeoutSeconds + 15)
    let session = URLSession(configuration: config)

    let semaphore = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable {
        var result: Result<(Int, Data), Error> = .failure(
            NSError(domain: "CLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Request did not complete"])
        )
    }
    let box = Box()

    let task = session.dataTask(with: request) { data, response, error in
        if let error {
            box.result = .failure(error)
        } else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            box.result = .success((status, data ?? Data()))
        }
        semaphore.signal()
    }
    task.resume()
    semaphore.wait()
    session.invalidateAndCancel()
    return box.result
}

private func sendDaemonRPC(
    daemonURL: String,
    command: DaemonCommand,
    timeoutSeconds: TimeInterval = 30
) -> Result<DaemonResult, Error> {
    let base = LoginHandoff.normalizeDaemonBaseURL(daemonURL)
    ensureLocalDaemonRunning(daemonURL: base)

    let endpoint = "\(base)/rpc"
    let payload: Data
    do {
        payload = try JSONEncoder().encode(command)
    } catch {
        return .failure(error)
    }

    switch sendHTTPRequest(urlString: endpoint, method: "POST", body: payload, timeoutSeconds: timeoutSeconds) {
    case .failure(let error):
        return .failure(error)
    case .success((_, let data)):
        do {
            let decoded = try JSONDecoder().decode(DaemonResult.self, from: data)
            return .success(decoded)
        } catch {
            let raw = String(decoding: data, as: UTF8.self)
            return .failure(NSError(
                domain: "CLI",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to decode daemon response: \(raw)"]
            ))
        }
    }
}

private func printPrettyJSON(_ value: JSONValue) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(value) {
        print(String(decoding: data, as: UTF8.self))
    }
}

private func parseXYCoordinates(in args: [String]) -> (x: Double, y: Double, filteredArgs: [String])? {
    for i in 0..<args.count {
        let arg = args[i]
        if arg.hasPrefix("--xy=") {
            let val = String(arg.dropFirst(5))
            let parts = val.split(separator: ",", maxSplits: 1)
            guard parts.count == 2,
                  let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let y = Double(parts[1].trimmingCharacters(in: .whitespaces)),
                  x.isFinite, y.isFinite
            else {
                return nil
            }
            var filtered = args
            filtered.remove(at: i)
            return (x, y, filtered)
        }
        if arg == "--xy" {
            guard i + 1 < args.count else { return nil }
            let next = args[i + 1]
            if next.contains(",") {
                let parts = next.split(separator: ",", maxSplits: 1)
                guard parts.count == 2,
                      let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                      let y = Double(parts[1].trimmingCharacters(in: .whitespaces)),
                      x.isFinite, y.isFinite
                else {
                    return nil
                }
                var filtered = args
                filtered.removeSubrange(i...(i + 1))
                return (x, y, filtered)
            }
            guard i + 2 < args.count,
                  let x = Double(next),
                  let y = Double(args[i + 2]),
                  x.isFinite, y.isFinite
            else {
                return nil
            }
            var filtered = args
            filtered.removeSubrange(i...(i + 2))
            return (x, y, filtered)
        }
    }
    return nil
}

private func writeFileAtomically(_ data: Data, toPath path: String) throws {
    let fileURL = URL(fileURLWithPath: path)
    let parentDir = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
    try data.write(to: fileURL, options: .atomic)
}

private func runDaemonCommandCLI(command: String, args: [String]) -> Int32 {
    let daemonURL = flagValue("--url", in: args) ?? defaultDaemonURL
    let base = LoginHandoff.normalizeDaemonBaseURL(daemonURL)

    switch command {
    case "health":
        switch sendHTTPRequest(urlString: "\(base)/health", method: "GET") {
        case .failure(let error):
            logStderr("Daemon unreachable at \(base): \(error.localizedDescription)")
            return 1
        case .success((let status, let data)):
            print(String(decoding: data, as: UTF8.self))
            return status == 200 ? 0 : 1
        }

    case "profiles":
        ensureLocalDaemonRunning(daemonURL: base)
        switch sendHTTPRequest(urlString: "\(base)/profiles", method: "GET") {
        case .failure(let error):
            logStderr("Daemon unreachable at \(base): \(error.localizedDescription)")
            return 1
        case .success((let status, let data)):
            if let result = try? JSONDecoder().decode(DaemonResult.self, from: data),
               result.ok, let payload = result.data
            {
                printPrettyJSON(payload)
                return 0
            }
            print(String(decoding: data, as: UTF8.self))
            return (200..<300).contains(status) ? 0 : 1
        }

    case "tabs":
        let profile = flagValue("--profile", in: args)
        return executeRPC(daemonURL: base, command: .listTabs(profile: profile))

    case "open":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--profile"])
        let url = pos.first ?? "about:blank"
        let profile = flagValue("--profile", in: args)
        let isEphemeral = hasFlag(["--ephemeral"], in: args)
        if isEphemeral, let profile, !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logStderr("Error: Cannot specify both '--ephemeral' and '--profile' ('\(profile)'); they are mutually exclusive.")
            return 2
        }
        return executeRPC(
            daemonURL: base,
            command: .openTab(url: url, profile: profile, ephemeral: isEphemeral ? true : nil)
        )

    case "navigate":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser navigate <tabId> <url>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .navigate(tabId: pos[0], url: pos[1]))

    case "snapshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--selector", "--max-elements", "--out"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser snapshot <tabId> [--selector <css>] [--max-elements <N>] [--out <file>] [--json]")
            return 2
        }
        let selector = flagValue("--selector", in: args)
        let maxElements: Int?
        if let rawMax = flagValue("--max-elements", in: args) {
            guard let parsed = Int(rawMax), parsed >= 1 else {
                logStderr("Invalid --max-elements value '\(rawMax)' (expected positive integer).")
                return 2
            }
            maxElements = parsed
        } else {
            maxElements = nil
        }
        let outPath = flagValue("--out", in: args)
        let wantJSON = hasFlag(["--json"], in: args)

        switch sendDaemonRPC(
            daemonURL: base,
            command: .snapshot(tabId: tabId, selector: selector, maxElements: maxElements)
        ) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(result.error ?? "Unknown error")")
                return 1
            }

            let decodedSnap: PageSnapshot? = {
                guard let encoded = try? JSONEncoder().encode(data) else { return nil }
                return try? JSONDecoder().decode(PageSnapshot.self, from: encoded)
            }()

            if let outPath, !outPath.isEmpty {
                let outputText: String
                if wantJSON {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    outputText = (try? encoder.encode(data)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                } else if let snap = decodedSnap {
                    outputText = formatCompactTree(snap)
                } else {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    outputText = (try? encoder.encode(data)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                }

                do {
                    try writeFileAtomically(Data(outputText.utf8), toPath: outPath)
                } catch {
                    logStderr("Failed to write snapshot to '\(outPath)': \(error.localizedDescription)")
                    return 1
                }

                print("Saved snapshot to \(outPath)")
                if let snap = decodedSnap {
                    let title = snap.title.isEmpty ? "(untitled)" : snap.title
                    let countInfo: String
                    if let total = snap.totalElementCount, total > snap.elements.count {
                        countInfo = "\(snap.elements.count)/\(total) elements"
                    } else {
                        countInfo = "\(snap.elements.count) elements"
                    }
                    print("[\(snap.tabId) | profile: \(snap.profile) | epoch: \(snap.epoch)] \(title) — \(snap.url) (\(countInfo))")
                    if let diag = snap.diagnosticSummary, !diag.isEmpty {
                        print(diag)
                    }
                }
                return 0
            }

            if wantJSON {
                printPrettyJSON(data)
                return 0
            }
            if let snap = decodedSnap {
                print(formatCompactTree(snap))
            } else {
                printPrettyJSON(data)
            }
            return 0
        }

    case "click":
        let hasXY = args.contains { $0 == "--xy" || $0.hasPrefix("--xy=") }
        if hasXY {
            guard let xy = parseXYCoordinates(in: args) else {
                logStderr("Usage: vapor-browser click <tabId> (<ref> --epoch <N> | --xy <x> <y>)")
                return 2
            }
            let pos = positionalArgs(in: xy.filteredArgs, valueFlags: ["--url", "--epoch"])
            guard let tabId = pos.first else {
                logStderr("Usage: vapor-browser click <tabId> (<ref> --epoch <N> | --xy <x> <y>)")
                return 2
            }
            return executeRPC(daemonURL: base, command: .clickXY(tabId: tabId, x: xy.x, y: xy.y))
        }

        let pos = positionalArgs(in: args, valueFlags: ["--url", "--epoch"])
        let epochStr = flagValue("--epoch", in: args) ?? (pos.count >= 3 ? pos[2] : nil)
        guard pos.count >= 2, let epochStr, let epoch = UInt64(epochStr) else {
            logStderr("Usage: vapor-browser click <tabId> (<ref> --epoch <N> | --xy <x> <y>)")
            return 2
        }
        return executeRPC(daemonURL: base, command: .click(tabId: pos[0], ref: pos[1], epoch: epoch))

    case "type":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--epoch"])
        let epochStr = flagValue("--epoch", in: args) ?? (pos.count >= 4 ? pos[3] : nil)
        guard pos.count >= 3, let epochStr, let epoch = UInt64(epochStr) else {
            logStderr("Usage: vapor-browser type <tabId> <ref> <text> --epoch <N> [--submit]")
            return 2
        }
        let submit = hasFlag(["--submit"], in: args)
        return executeRPC(
            daemonURL: base,
            command: .type(tabId: pos[0], ref: pos[1], text: pos[2], epoch: epoch, submit: submit)
        )

    case "press":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser press <tabId> <key>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .press(tabId: pos[0], key: pos[1]))

    case "wait":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--selector", "--text", "--timeout"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>]")
            return 2
        }
        let selector = flagValue("--selector", in: args)
        let text = flagValue("--text", in: args)
        guard (selector != nil && !(selector?.isEmpty ?? true)) || (text != nil && !(text?.isEmpty ?? true)) else {
            logStderr("Usage: vapor-browser wait <tabId> [--selector <css>] [--text <str>] [--timeout <secs>] (at least one of --selector or --text is required)")
            return 2
        }
        let timeoutSecs: Double
        if let rawTimeout = flagValue("--timeout", in: args) {
            guard let parsed = Double(rawTimeout), parsed.isFinite, parsed > 0 else {
                logStderr("Invalid --timeout value '\(rawTimeout)' (expected positive number of seconds).")
                return 2
            }
            timeoutSecs = parsed
        } else {
            timeoutSecs = 10.0
        }

        let httpTimeout = max(30.0, min(timeoutSecs, 120.0) + 10.0)
        switch sendDaemonRPC(
            daemonURL: base,
            command: .wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeoutSecs),
            timeoutSeconds: httpTimeout
        ) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok else {
                logStderr("Error: \(result.error ?? "Unknown error")")
                return 1
            }
            if let data = result.data {
                printPrettyJSON(data)
                if data["matched"]?.boolValue == false {
                    return 1
                }
            }
            return 0
        }

    case "back":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser back <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .back(tabId: tabId))

    case "reload":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser reload <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .reload(tabId: tabId))

    case "logs":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser logs <tabId> [--clear]")
            return 2
        }
        let clear = hasFlag(["--clear"], in: args)
        return executeRPC(daemonURL: base, command: .logs(tabId: tabId, clear: clear))

    case "eval":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser eval <tabId> <expression>")
            return 2
        }
        let expression = pos.dropFirst().joined(separator: " ")
        return executeRPC(daemonURL: base, command: .eval(tabId: pos[0], expression: expression))

    case "screenshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--path", "--out"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser screenshot <tabId> [--out <file.png> | --path <file.png>] [--annotate]")
            return 2
        }
        let outPath = flagValue("--out", in: args) ?? flagValue("--path", in: args)
        let annotate = hasFlag(["--annotate"], in: args)

        if let outPath, !outPath.isEmpty {
            switch sendDaemonRPC(
                daemonURL: base,
                command: .screenshot(tabId: tabId, path: nil, annotate: annotate)
            ) {
            case .failure(let error):
                logStderr("RPC failed: \(error.localizedDescription)")
                return 1
            case .success(let result):
                guard result.ok, let data = result.data else {
                    logStderr("Error: \(result.error ?? "Unknown error")")
                    return 1
                }
                guard let encoded = try? JSONEncoder().encode(data),
                      let shot = try? JSONDecoder().decode(BrowserScreenshotResult.self, from: encoded),
                      let pngData = Data(base64Encoded: shot.base64Data)
                else {
                    logStderr("Error: Failed to decode PNG screenshot data from daemon.")
                    return 1
                }
                do {
                    try writeFileAtomically(pngData, toPath: outPath)
                } catch {
                    logStderr("Failed to write screenshot to '\(outPath)': \(error.localizedDescription)")
                    return 1
                }
                let summary: [String: JSONValue] = [
                    "tabId": .string(shot.tabId),
                    "path": .string(outPath),
                    "bytes": .int(Int64(pngData.count)),
                ]
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let summaryData = try? encoder.encode(summary) {
                    print(String(decoding: summaryData, as: UTF8.self))
                }
                return 0
            }
        }

        return executeRPC(daemonURL: base, command: .screenshot(tabId: tabId, path: nil, annotate: annotate))

    case "close":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser close <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .closeTab(tabId: tabId))

    case "show":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--message"])
        let tabId = pos.first
        let hide = hasFlag(["--hide"], in: args)
        let message = flagValue("--message", in: args)
        let wait = hasFlag(["--wait"], in: args)
        let timeout: TimeInterval = (!hide && wait) ? 3600 : 30
        return executeRPC(
            daemonURL: base,
            command: .showWindow(tabId: tabId, visible: !hide, message: message, wait: wait ? true : nil),
            timeoutSeconds: timeout
        )

    default:
        logStderr("Unknown command '\(command)'. Run `vapor-browser --help` for usage.")
        return 2
    }
}

private func executeRPC(
    daemonURL: String,
    command: DaemonCommand,
    timeoutSeconds: TimeInterval = 30
) -> Int32 {
    switch sendDaemonRPC(daemonURL: daemonURL, command: command, timeoutSeconds: timeoutSeconds) {
    case .failure(let error):
        logStderr("RPC failed: \(error.localizedDescription)")
        return 1
    case .success(let result):
        guard result.ok else {
            logStderr("Error: \(result.error ?? "Unknown error")")
            return 1
        }
        if let data = result.data {
            printPrettyJSON(data)
        }
        return 0
    }
}

// MARK: - LaunchAgent Service Management (service install | uninstall | status)

private func runLaunchctl(_ arguments: [String]) -> (status: Int32, stdout: String, stderr: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments

    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe

    do {
        try process.run()
    } catch {
        return (-1, "", error.localizedDescription)
    }

    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    return (
        process.terminationStatus,
        String(decoding: outData, as: UTF8.self),
        String(decoding: errData, as: UTF8.self)
    )
}

private func resolveServiceBinaryPath(explicit: String?) -> String {
    if let explicit {
        let expanded = (explicit as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(expanded)
            .standardizedFileURL.path
    }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser.path
    let candidates = [
        "/Applications/VaporBrowser.app/Contents/MacOS/vapor-browser",
        "\(home)/Applications/VaporBrowser.app/Contents/MacOS/vapor-browser",
        "\(home)/.local/bin/vapor-browser",
    ]
    for path in candidates where fm.isExecutableFile(atPath: path) {
        return path
    }
    return resolveCurrentExecutableURL().path
}

private func runService(args: [String]) -> Int32 {
    guard let action = args.first else {
        logStderr("Usage: vapor-browser service <install|uninstall|status> [options]")
        return 2
    }
    let actionArgs = Array(args.dropFirst())
    let uid = getuid()
    let domain = "gui/\(uid)"
    let serviceTarget = "\(domain)/\(LaunchAgentConfig.label)"
    let plistURL = LaunchAgentConfig.defaultPlistURL()
    let logURL = LaunchAgentConfig.defaultLogURL()

    switch action {
    case "install":
        let explicitBinary = flagValue("--binary", in: actionArgs)
        let rawListen = flagValue("--listen", in: actionArgs)
            ?? "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"
        guard let parsedListen = parseListenAddress(rawListen) else {
            logStderr("Invalid --listen address '\(rawListen)'. Expected host:port (e.g. 127.0.0.1:7846).")
            return 2
        }
        let normalizedListen = "\(parsedListen.host):\(parsedListen.port)"

        let maxTabs: Int
        if let rawMaxTabs = flagValue("--max-tabs", in: actionArgs) {
            guard let parsedMax = Int(rawMaxTabs), parsedMax >= 1 else {
                logStderr("Invalid --max-tabs value '\(rawMaxTabs)' (expected integer >= 1).")
                return 2
            }
            maxTabs = parsedMax
        } else {
            maxTabs = TabReaperPolicy.defaultMaxTabs
        }

        let idleTTL = flagValue("--idle-ttl", in: actionArgs) ?? "30m"
        guard TabReaperPolicy.parseDurationMs(idleTTL) != nil else {
            logStderr("Invalid --idle-ttl value '\(idleTTL)'. Expected duration like '30m', '2h', '60s', or '0'.")
            return 2
        }

        // Carry the admission flags into the LaunchAgent, with the same fail-closed checks as `serve`.
        var admissionArgs: [String] = []
        switch resolveServeToken(args: actionArgs, environment: [:]) {
        case .failure(let problem):
            logStderr(problem.message)
            return 2
        case .success(let token):
            if token != nil, let tokenPath = flagValue("--auth-token-file", in: actionArgs) {
                let absolute = URL(fileURLWithPath: (tokenPath as NSString).expandingTildeInPath).standardizedFileURL.path
                admissionArgs += ["--auth-token-file", absolute]
            }
        }
        let serviceOrigins = RequestAdmission.parseList(flagValue("--allow-origin", in: actionArgs))
        let badServiceOrigins = RequestAdmission.invalidOrigins(in: serviceOrigins)
        guard badServiceOrigins.isEmpty else {
            logStderr("Invalid --allow-origin value(s): \(badServiceOrigins.joined(separator: ", ")).")
            return 2
        }
        if let origins = flagValue("--allow-origin", in: actionArgs), !serviceOrigins.isEmpty {
            admissionArgs += ["--allow-origin", origins]
        }
        if let hosts = flagValue("--allow-host", in: actionArgs), !RequestAdmission.parseList(hosts).isEmpty {
            admissionArgs += ["--allow-host", hosts]
        }
        if hasFlag(["--allow-unauthenticated"], in: actionArgs) {
            admissionArgs.append("--allow-unauthenticated")
        }
        let serviceAdmission = RequestAdmission(listenHost: parsedListen.host)
        if !serviceAdmission.isLoopbackOnly,
           !admissionArgs.contains("--auth-token-file"),
           !admissionArgs.contains("--allow-unauthenticated")
        {
            logStderr("Refusing to install a service on \(parsedListen.host) without a token. Pass --auth-token-file <path>, or --allow-unauthenticated if the network itself is the boundary.")
            return 2
        }

        let candidateBinary = resolveServiceBinaryPath(explicit: explicitBinary)
        let validatedBinary: String
        switch LaunchAgentConfig.validateBinaryPath(candidateBinary, allowBuildDir: explicitBinary != nil) {
        case .success(let path):
            validatedBinary = path
        case .failure(let error):
            logStderr("Error: \(error.localizedDescription)")
            return 2
        }

        guard FileManager.default.isExecutableFile(atPath: validatedBinary) else {
            logStderr("Error: Binary path '\(validatedBinary)' does not exist or is not executable.")
            return 2
        }

        let printRes = runLaunchctl(["print", serviceTarget])
        let healthBase = "http://\(normalizedListen)"
        if printRes.status != 0 && isDaemonHealthy(baseURL: healthBase, timeoutSeconds: 0.5) {
            logStderr(
                "Warning: A manual vapor-browser daemon is already responding at \(healthBase)/health while LaunchAgent '\(LaunchAgentConfig.label)' is not loaded. Stop the manual daemon first so launchd does not crash-loop on EADDRINUSE."
            )
        }

        let plistXML = LaunchAgentConfig.renderPlistXML(
            binaryPath: validatedBinary,
            listen: normalizedListen,
            maxTabs: maxTabs,
            idleTTL: idleTTL,
            logPath: logURL.path,
            extraArguments: admissionArgs
        )

        do {
            try FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try writeFileAtomically(Data(plistXML.utf8), toPath: plistURL.path)
        } catch {
            logStderr("Failed to write LaunchAgent plist to '\(plistURL.path)': \(error.localizedDescription)")
            return 1
        }

        // Unload any previous instance before bootstrapping the updated plist.
        _ = runLaunchctl(["bootout", serviceTarget])

        let bootstrapRes = runLaunchctl(["bootstrap", domain, plistURL.path])
        if bootstrapRes.status != 0 {
            let detail = bootstrapRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = bootstrapRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = !detail.isEmpty ? detail : fallback
            logStderr("launchctl bootstrap failed (exit \(bootstrapRes.status)): \(msg)")
            return 1
        }

        print("Installed and loaded LaunchAgent '\(LaunchAgentConfig.label)'")
        print("  Plist:    \(plistURL.path)")
        print("  Binary:   \(validatedBinary)")
        print("  Listen:   \(normalizedListen)")
        print("  Max tabs: \(maxTabs)")
        print("  Idle TTL: \(idleTTL)")
        print("  Log:      \(logURL.path)")
        return 0

    case "uninstall":
        _ = runLaunchctl(["bootout", serviceTarget])
        let fm = FileManager.default
        if fm.fileExists(atPath: plistURL.path) {
            do {
                try fm.removeItem(at: plistURL)
            } catch {
                logStderr("Failed to remove LaunchAgent plist '\(plistURL.path)': \(error.localizedDescription)")
                return 1
            }
            print("Uninstalled LaunchAgent '\(LaunchAgentConfig.label)' and removed \(plistURL.path)")
        } else {
            print("LaunchAgent '\(LaunchAgentConfig.label)' is not installed (no plist at \(plistURL.path))")
        }
        return 0

    case "status":
        let daemonURL = flagValue("--url", in: actionArgs) ?? defaultDaemonURL
        let base = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL
        let plistExists = FileManager.default.fileExists(atPath: plistURL.path)
        let printRes = runLaunchctl(["print", serviceTarget])
        let loaded = printRes.status == 0

        var pidLine: String?
        var stateLine: String?
        if loaded {
            for rawLine in printRes.stdout.components(separatedBy: "\n") {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if pidLine == nil, trimmed.hasPrefix("pid = ") {
                    pidLine = String(trimmed.dropFirst("pid = ".count))
                } else if stateLine == nil, trimmed.hasPrefix("state = ") {
                    stateLine = String(trimmed.dropFirst("state = ".count))
                }
            }
        }

        let healthStatus: String
        switch sendHTTPRequest(urlString: "\(base)/health", method: "GET", timeoutSeconds: 1.5) {
        case .success((let code, let data)) where code == 200:
            let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            healthStatus = "ok (\(base)/health -> \(body))"
        case .success((let code, _)):
            healthStatus = "HTTP \(code) (\(base)/health)"
        case .failure:
            healthStatus = "unreachable (\(base)/health)"
        }

        print("Label:       \(LaunchAgentConfig.label)")
        print("Plist:       \(plistExists ? "installed" : "missing") (\(plistURL.path))")
        if loaded {
            var details: [String] = []
            if let stateLine { details.append("state=\(stateLine)") }
            if let pidLine { details.append("pid=\(pidLine)") }
            let suffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"
            print("LaunchAgent: loaded\(suffix)")
        } else {
            print("LaunchAgent: not loaded")
        }
        print("Health:      \(healthStatus)")
        return 0

    default:
        logStderr("Unknown service subcommand '\(action)'. Expected: install, uninstall, or status.")
        return 2
    }
}

// MARK: - LaunchServices start

/// The version the installed service reports on `/health`, read from the LaunchAgent's `--listen`.
private func installedServiceHealthVersion() -> String? {
    var listen = "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"
    if let plist = NSDictionary(contentsOf: LaunchAgentConfig.defaultPlistURL()),
       let arguments = plist["ProgramArguments"] as? [String],
       let index = arguments.firstIndex(of: "--listen"), index + 1 < arguments.count
    {
        listen = arguments[index + 1]
    }
    guard let parsed = parseListenAddress(listen) else { return nil }
    let host = (parsed.host == "0.0.0.0" || parsed.host == "::") ? "127.0.0.1" : parsed.host
    let hostPart = host.contains(":") ? "[\(host)]" : host
    guard case .success((200, let data)) = sendHTTPRequest(
        urlString: "http://\(hostPart):\(parsed.port)/health", method: "GET", timeoutSeconds: 1.5
    ) else {
        return nil
    }
    return (try? JSONDecoder().decode([String: String].self, from: data))?["version"]
}

/// Whether this executable is the one the LaunchAgent runs (its first `ProgramArguments` entry).
private func isInstalledServiceBinary() -> Bool {
    guard let plist = NSDictionary(contentsOf: LaunchAgentConfig.defaultPlistURL()),
          let binary = (plist["ProgramArguments"] as? [String])?.first
    else {
        return false
    }
    let mine = resolveCurrentExecutableURL().resolvingSymlinksInPath().standardizedFileURL.path
    return URL(fileURLWithPath: binary).resolvingSymlinksInPath().standardizedFileURL.path == mine
}

/// A LaunchServices start has no terminal, so write where a person can find it: the service log
/// (`~/Library/Logs/vapor-browser.log`) and the unified log (Console.app).
private func reportLaunchServicesProblem(_ message: String) {
    NSLog("vapor-browser: %@", message)
    logStderr(message)
    let logURL = LaunchAgentConfig.defaultLogURL()
    let line = Data("[vapor-browser] \(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? line.write(to: logURL)
    }
}

// MARK: - Main Entry Point

let rawArgs = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }

if rawArgs.isEmpty {
    // Finder, `open` and Sparkle's relaunch start the app through LaunchServices with no
    // arguments. Hand control back to the installed LaunchAgent instead of leaving it down.
    let action = NoArgumentLaunch.decide(
        arguments: rawArgs,
        runningFromAppBundle: Bundle.main.bundleURL.pathExtension == "app",
        stdinIsTerminal: isatty(STDIN_FILENO) != 0,
        stdoutIsTerminal: isatty(STDOUT_FILENO) != 0,
        launchAgentInstalled: FileManager.default.fileExists(atPath: LaunchAgentConfig.defaultPlistURL().path)
    )
    if action == .kickstartService {
        let target = "gui/\(getuid())/\(LaunchAgentConfig.label)"
        // After an update, KeepAlive may have respawned the old daemon, which can take several
        // seconds to listen. Wait for it (up to ~15 s) while the service is loaded, so a slow
        // start is not mistaken for "not running" and the old code left in place.
        var runningVersion = installedServiceHealthVersion()
        if runningVersion == nil, runLaunchctl(["print", target]).status == 0 {
            let deadline = Date().addingTimeInterval(15)
            while runningVersion == nil, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.5)
                runningVersion = installedServiceHealthVersion()
            }
        }
        let arguments = NoArgumentLaunch.kickstartArguments(
            serviceTarget: target, runningVersion: runningVersion, thisVersion: appVersion,
            isServiceBinary: isInstalledServiceBinary()
        )
        let result = runLaunchctl(arguments)
        if result.status != 0 {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            reportLaunchServicesProblem(
                "Could not start the Vapor Browser service (launchctl \(arguments.joined(separator: " ")) exited \(result.status): \(detail)). Run `vapor-browser service install`."
            )
        } else if arguments.contains("-k") {
            reportLaunchServicesProblem(
                "Restarted the Vapor Browser service: it was running \(runningVersion ?? "?"), this bundle is \(appVersion)."
            )
        }
        exit(0)
    }
    printHelp()
    exit(0)
}

if hasFlag(["-h", "--help"], in: [rawArgs[0]]) {
    printHelp()
    exit(0)
}

if hasFlag(["-v", "--version"], in: [rawArgs[0]]) {
    print("vapor-browser \(appVersion)")
    exit(0)
}

let subcommand = rawArgs[0]
let subArgs = Array(rawArgs.dropFirst())

switch subcommand {
case "serve":
    exit(runServe(args: subArgs))

case "service":
    exit(runService(args: subArgs))

case "login":
    exit(runLogin(args: subArgs))

case "mcp":
    if hasFlag(["--standalone"], in: subArgs) {
        McpStdio.runStandalone()
        exit(0)
    } else {
        let daemonURL = flagValue("--url", in: subArgs) ?? defaultDaemonURL
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await McpStdio.runDaemonProxy(daemonURL: daemonURL)
            semaphore.signal()
        }
        semaphore.wait()
        exit(0)
    }

case "mcp-config":
    exit(runMcpConfig(args: subArgs))

case "skill":
    print(VaporSkillDocument.markdown)
    exit(0)

case "render-marketing":
    // Maintainer command: writes README and website screenshots from the real handoff UI.
    guard let outputDir = subArgs.first(where: { !$0.hasPrefix("-") }) else {
        logStderr("Usage: vapor-browser render-marketing <output-dir>")
        exit(2)
    }
    do {
        for path in try MarketingRenderer.renderAll(to: outputDir) {
            print(path)
        }
        exit(0)
    } catch {
        logStderr("render-marketing failed: \(error)")
        exit(1)
    }

case "check-updates":
    let feedURL = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        ?? "https://github.com/hraness/vapor-browser/releases/latest/download/appcast.xml"
    print("vapor-browser v\(appVersion) (build \(VaporBrowserVersion.buildNumber))")
    print("Appcast feed: \(feedURL)")
    if BundlePlacement.isEmbeddedInAnotherApp(bundlePath: Bundle.main.bundleURL.path) {
        print("Automatic updates: handled by the app this copy is bundled in; Sparkle is disabled here.")
    } else if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
        print("Automatic updates: enabled via Sparkle 2 in daemon mode (`vapor-browser serve`); downloaded silently and installed when the daemon quits.")
    } else {
        print("Automatic updates: install VaporBrowser.app to enable Sparkle 2 background updates in daemon mode (`vapor-browser serve`).")
    }
    exit(0)

case "help":
    printHelp()
    exit(0)

case "version":
    print("vapor-browser \(appVersion)")
    exit(0)

default:
    exit(runDaemonCommandCLI(command: subcommand, args: subArgs))
}
