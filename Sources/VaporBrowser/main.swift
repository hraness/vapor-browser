import AppKit
import Foundation
import VaporBrowserCore
import WebKit

private let appVersion = "0.1.0"
private let defaultDaemonURL = ProcessInfo.processInfo.environment["VAPOR_BROWSER_URL"]
    ?? "http://\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

// MARK: - Usage & Help

private func printHelp() {
    let text = """
    vapor-browser v\(appVersion) — Native macOS WKWebView browser daemon & MCP server

    USAGE:
      vapor-browser <command> [options]

    DAEMON & MCP COMMANDS:
      serve [--listen host:port]            Start the background WKWebView daemon (default: 127.0.0.1:7846)
      mcp [--url <url>] [--standalone]      Run stdio MCP server (proxies to daemon or runs in-process)
      login <profile> [--url <https://...>] Open a visible WebKit window for interactive sign-in / 2FA
      mcp-config [--agent <name>] [--binary <path>] [--url <url>] [--json]
                                            Print ready-to-paste MCP config for coding agents
                                            Agents: claude, codex, antigravity, opencode, cursor,
                                                    windsurf, zed, goose, generic, all

    BROWSER CLI COMMANDS (talk to running daemon via --url or VAPOR_BROWSER_URL):
      health                                Check daemon health
      profiles                              List known profiles and WKWebsiteDataStore UUIDs
      tabs [--profile <name>]               List open tabs
      open [url] [--profile <name>]         Open a new tab (default: about:blank, profile: default)
      navigate <tabId> <url>                Navigate an open tab (increments snapshot epoch)
      snapshot <tabId> [--json]             Capture compact interactive element tree (@e1, @e2, ...)
      click <tabId> <ref> --epoch <N>       Click an element ref at snapshot epoch N
      type <tabId> <ref> <text> --epoch <N> [--submit]
                                            Type text into an element ref at snapshot epoch N
      eval <tabId> <expression>             Evaluate JavaScript inside a tab
      screenshot <tabId> [--path <file>]    Capture a PNG screenshot of a tab
      close <tabId>                         Close an open tab
      show [tabId] [--hide]                 Show or hide the native browser window

    GLOBAL OPTIONS:
      --url <http://host:port>              Daemon URL (env: VAPOR_BROWSER_URL, default: http://127.0.0.1:7846)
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
    appMenu.addItem(
        withTitle: "Quit Vapor Browser",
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

@MainActor
private func runServe(args: [String]) -> Int32 {
    let rawListen = flagValue("--listen", in: args)
        ?? ProcessInfo.processInfo.environment["VAPOR_BROWSER_URL"]
        ?? "\(VaporHttpServer.defaultHost):\(VaporHttpServer.defaultPort)"

    guard let parsed = parseListenAddress(rawListen) else {
        logStderr("Invalid --listen address '\(rawListen)'. Expected host:port (e.g. 127.0.0.1:7846).")
        return 2
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    installStandardMenus()

    let engine = WebKitEngine()
    let dispatcher = McpDispatcher(engine: engine)
    let server = VaporHttpServer(
        host: parsed.host,
        port: parsed.port,
        dispatcher: dispatcher,
        profilesProvider: {
            await engine.profilesSummary()
        }
    )

    do {
        try server.start()
    } catch {
        logStderr("Failed to start HTTP server: \(error.localizedDescription)")
        return 1
    }

    installShutdownSignals {
        logStderr("Shutting down vapor-browser daemon...")
        server.stop()
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    app.run()
    return 0
}

@MainActor
private final class LoginWindowDelegate: NSObject, NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }
}

@MainActor
private func runLogin(args: [String]) -> Int32 {
    let pos = positionalArgs(in: args, valueFlags: ["--url"])
    guard let rawProfile = pos.first else {
        logStderr("Usage: vapor-browser login <profile> [--url https://...]")
        return 2
    }

    let profile: String
    do {
        profile = try StoreId.normalizeProfile(rawProfile)
    } catch {
        logStderr(error.localizedDescription)
        return 2
    }

    let rawURL = flagValue("--url", in: args) ?? (pos.count > 1 ? pos[1] : "about:blank")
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

    let storeId = StoreId.uuid(for: profile)
    logStderr("Opening interactive WebKit login window for profile '\(profile)' (storeId: \(storeId.uuidString))")
    logStderr("Close the window when sign-in is complete; cookies & session state persist automatically.")

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    installStandardMenus()

    let store = WKWebsiteDataStore(forIdentifier: storeId)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = store

    let rect = NSRect(x: 0, y: 0, width: 1280, height: 860)
    let window = NSWindow(
        contentRect: rect,
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false
    )
    window.title = "Vapor Browser Login — \(profile)"
    window.center()

    let webView = WKWebView(frame: rect, configuration: config)
    webView.autoresizingMask = [.width, .height]
    let navDelegate = TabNavigationDelegate()
    webView.navigationDelegate = navDelegate
    webView.uiDelegate = navDelegate
    window.contentView = webView

    let windowDelegate = LoginWindowDelegate()
    window.delegate = windowDelegate

    if targetURL.absoluteString != "about:blank" {
        webView.load(URLRequest(url: targetURL))
    }

    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    installShutdownSignals {
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    app.run()
    // Keep delegates alive across app.run().
    _ = (windowDelegate, navDelegate)
    return 0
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

// MARK: - Daemon HTTP Client for Direct CLI Commands

private func sendHTTPRequest(
    urlString: String,
    method: String,
    body: Data? = nil
) -> Result<(Int, Data), Error> {
    guard let url = URL(string: urlString) else {
        return .failure(NSError(domain: "CLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL: \(urlString)"]))
    }

    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
    }

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 60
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
    return box.result
}

private func sendDaemonRPC(daemonURL: String, command: DaemonCommand) -> Result<DaemonResult, Error> {
    let base = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL
    let endpoint = "\(base)/rpc"
    let payload: Data
    do {
        payload = try JSONEncoder().encode(command)
    } catch {
        return .failure(error)
    }

    switch sendHTTPRequest(urlString: endpoint, method: "POST", body: payload) {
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

private func runDaemonCommandCLI(command: String, args: [String]) -> Int32 {
    let daemonURL = flagValue("--url", in: args) ?? defaultDaemonURL
    let base = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL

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
        switch sendHTTPRequest(urlString: "\(base)/profiles", method: "GET") {
        case .failure(let error):
            logStderr("Daemon unreachable at \(base): \(error.localizedDescription)")
            return 1
        case .success((_, let data)):
            if let result = try? JSONDecoder().decode(DaemonResult.self, from: data),
               result.ok, let payload = result.data
            {
                printPrettyJSON(payload)
                return 0
            }
            print(String(decoding: data, as: UTF8.self))
            return 0
        }

    case "tabs":
        let profile = flagValue("--profile", in: args)
        return executeRPC(daemonURL: base, command: .listTabs(profile: profile))

    case "open":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--profile"])
        let url = pos.first ?? "about:blank"
        let profile = flagValue("--profile", in: args)
        return executeRPC(daemonURL: base, command: .openTab(url: url, profile: profile))

    case "navigate":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser navigate <tabId> <url>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .navigate(tabId: pos[0], url: pos[1]))

    case "snapshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser snapshot <tabId> [--json]")
            return 2
        }
        let wantJSON = hasFlag(["--json"], in: args)
        switch sendDaemonRPC(daemonURL: base, command: .snapshot(tabId: tabId)) {
        case .failure(let error):
            logStderr("RPC failed: \(error.localizedDescription)")
            return 1
        case .success(let result):
            guard result.ok, let data = result.data else {
                logStderr("Error: \(result.error ?? "Unknown error")")
                return 1
            }
            if wantJSON {
                printPrettyJSON(data)
                return 0
            }
            if let encoded = try? JSONEncoder().encode(data),
               let snap = try? JSONDecoder().decode(PageSnapshot.self, from: encoded)
            {
                print(formatCompactTree(snap))
            } else {
                printPrettyJSON(data)
            }
            return 0
        }

    case "click":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--epoch"])
        let epochStr = flagValue("--epoch", in: args) ?? (pos.count >= 3 ? pos[2] : nil)
        guard pos.count >= 2, let epochStr, let epoch = UInt64(epochStr) else {
            logStderr("Usage: vapor-browser click <tabId> <ref> --epoch <N>")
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

    case "eval":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard pos.count >= 2 else {
            logStderr("Usage: vapor-browser eval <tabId> <expression>")
            return 2
        }
        let expression = pos.dropFirst().joined(separator: " ")
        return executeRPC(daemonURL: base, command: .eval(tabId: pos[0], expression: expression))

    case "screenshot":
        let pos = positionalArgs(in: args, valueFlags: ["--url", "--path"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser screenshot <tabId> [--path <file.png>]")
            return 2
        }
        let path = flagValue("--path", in: args)
        return executeRPC(daemonURL: base, command: .screenshot(tabId: tabId, path: path))

    case "close":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        guard let tabId = pos.first else {
            logStderr("Usage: vapor-browser close <tabId>")
            return 2
        }
        return executeRPC(daemonURL: base, command: .closeTab(tabId: tabId))

    case "show":
        let pos = positionalArgs(in: args, valueFlags: ["--url"])
        let tabId = pos.first
        let hide = hasFlag(["--hide"], in: args)
        return executeRPC(daemonURL: base, command: .showWindow(tabId: tabId, visible: !hide))

    default:
        logStderr("Unknown command '\(command)'. Run `vapor-browser --help` for usage.")
        return 2
    }
}

private func executeRPC(daemonURL: String, command: DaemonCommand) -> Int32 {
    switch sendDaemonRPC(daemonURL: daemonURL, command: command) {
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

// MARK: - Main Entry Point

let rawArgs = Array(CommandLine.arguments.dropFirst())

if rawArgs.isEmpty || hasFlag(["-h", "--help"], in: [rawArgs[0]]) {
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

case "help":
    printHelp()
    exit(0)

case "version":
    print("vapor-browser \(appVersion)")
    exit(0)

default:
    exit(runDaemonCommandCLI(command: subcommand, args: subArgs))
}
