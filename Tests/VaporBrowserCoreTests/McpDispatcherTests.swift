import Foundation
import VaporBrowserCore
import XCTest

/// In-memory `BrowserEngine` backed by `BrowserSessionLedger` for headless MCP testing.
actor MockBrowserEngine: BrowserEngine {
    private var ledger = BrowserSessionLedger()
    private var windowVisible = false
    private var diagnosticsByTab: [String: TabDiagnosticBuffer] = [:]
    private(set) var lastSnapshotSelector: String?
    private(set) var lastSnapshotMaxElements: Int?
    private(set) var lastScreenshotAnnotated: Bool = false
    private(set) var lastWaitTimeout: Double?
    private(set) var lastShowMessage: String?
    private(set) var lastShowWaited: Bool = false
    var nextHandoffStatus: String = "done"
    var waitShouldMatch: Bool = true

    func seedDiagnostic(tabId: String, entry: DiagnosticEntry) {
        var buf = diagnosticsByTab[tabId] ?? TabDiagnosticBuffer()
        buf.append(entry)
        diagnosticsByTab[tabId] = buf
    }

    func listTabs(profile: String?) async throws -> [BrowserTabInfo] {
        ledger.listTabs(profile: profile).map(BrowserTabInfo.init(record:))
    }

    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile, ephemeral: false)
    }

    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        let record = try ledger.openTab(
            profile: profile,
            url: url,
            title: "Loaded: \(url)",
            ephemeral: ephemeral
        )
        return BrowserTabInfo(record: record)
    }

    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo {
        let record = try ledger.navigate(tabId: tabId, url: url)
        return BrowserTabInfo(record: record)
    }

    func snapshot(tabId: String) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId, selector: nil, maxElements: nil)
    }

    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot {
        guard let existing = ledger.tab(for: tabId) else {
            if ledger.closedTabs.contains(tabId) {
                throw SessionError.tabClosed(tabId: tabId)
            }
            throw SessionError.tabNotFound(tabId: tabId)
        }
        lastSnapshotSelector = selector
        lastSnapshotMaxElements = maxElements
        let allElements = [
            SnapshotElement(ref: "@e1", role: "button", name: "Sign in", selector: "#signin", tag: "button"),
            SnapshotElement(ref: "@e2", role: "textbox", name: "Email", selector: "input[name=\"email\"]", tag: "input", value: ""),
        ]
        let capped: [SnapshotElement]
        if let maxElements, maxElements < allElements.count {
            capped = Array(allElements.prefix(maxElements))
        } else {
            capped = allElements
        }
        let updated = try ledger.recordSnapshot(
            tabId: tabId,
            url: existing.url,
            title: "Page for \(existing.url)",
            refs: capped.map(\.ref)
        )
        return PageSnapshot(
            tabId: updated.tabId,
            profile: updated.profile,
            url: updated.url,
            title: updated.title,
            epoch: updated.epoch,
            elements: capped,
            textPreview: "Mock body for \(updated.url)",
            totalElementCount: allElements.count,
            diagnosticSummary: diagnosticsByTab[tabId]?.summaryLine()
        )
    }

    func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Clicked (\(x), \(y)) on \(tabId)"
    }

    func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        return BrowserActionResult(
            tabId: record.tabId,
            ref: ref,
            epoch: record.epoch,
            message: "Clicked \(ref) on \(record.tabId) at epoch \(record.epoch)"
        )
    }

    func type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        return BrowserActionResult(
            tabId: record.tabId,
            ref: ref,
            epoch: record.epoch,
            message: "Typed \(text.count) chars into \(ref) on \(record.tabId) (submit=\(submit))"
        )
    }

    func eval(tabId: String, expression: String) async throws -> BrowserEvalResult {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return BrowserEvalResult(tabId: tabId, value: .object(["evaluated": .string(expression)]))
    }

    func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path, annotate: false)
    }

    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        lastScreenshotAnnotated = annotate
        return BrowserScreenshotResult(
            tabId: tabId,
            mimeType: "image/png",
            base64Data: "iVBORw0KGgo=",
            savedPath: path
        )
    }

    func press(tabId: String, key: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Pressed \(key) on \(tabId)"
    }

    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        lastWaitTimeout = timeoutSecs
        return waitShouldMatch
    }

    func back(tabId: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Navigated back on \(tabId)"
    }

    func reload(tabId: String) async throws -> String {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return "Reloaded \(tabId)"
    }

    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        let entries = diagnosticsByTab[tabId]?.entries() ?? []
        if clear {
            diagnosticsByTab[tabId]?.clear()
        }
        return entries
    }

    func closeTab(tabId: String) async throws -> BrowserTabInfo {
        let record = try ledger.closeTab(tabId: tabId)
        return BrowserTabInfo(record: record)
    }

    func showWindow(tabId: String?, visible: Bool) async throws -> String {
        windowVisible = visible
        return visible ? "Window shown" : "Window hidden"
    }

    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        lastShowMessage = message
        lastShowWaited = false
        return try await showWindow(tabId: tabId, visible: visible)
    }

    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        lastShowMessage = message
        lastShowWaited = true
        windowVisible = false
        let tabs = ledger.listTabs(profile: nil)
        let tab = tabId.flatMap { id in tabs.first(where: { $0.tabId == id }) } ?? tabs.last
        return HandoffResult(
            status: nextHandoffStatus,
            tabId: tab?.tabId ?? tabId ?? "",
            url: tab?.url ?? "",
            title: tab?.title ?? ""
        )
    }

    func setNextHandoffStatus(_ status: String) {
        nextHandoffStatus = status
    }

    func invariants() -> [String] {
        ledger.checkInvariants()
    }
}

final class McpDispatcherTests: XCTestCase {
    func testFullMcpJsonRpcRoundTrip() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        // 1. initialize
        let initReq = McpRequest(id: .int(1), method: "initialize")
        let initResp = await dispatcher.handle(initReq)
        XCTAssertNotNil(initResp)
        XCTAssertNil(initResp?.error)
        XCTAssertEqual(initResp?.result?["serverInfo"]?["name"]?.stringValue, "vapor-browser")
        XCTAssertEqual(initResp?.result?["serverInfo"]?["version"]?.stringValue, VaporBrowserVersion.current)

        // 2. notifications/initialized (no response)
        let notifResp = await dispatcher.handle(McpRequest(id: nil, method: "notifications/initialized"))
        XCTAssertNil(notifResp)

        // 3. ping
        let pingResp = await dispatcher.handle(McpRequest(id: .string("p1"), method: "ping"))
        XCTAssertEqual(pingResp?.id, .string("p1"))
        XCTAssertNil(pingResp?.error)

        // 4. tools/list verifies all 15 canonical tools
        let listResp = await dispatcher.handle(McpRequest(id: .int(2), method: "tools/list"))
        let tools = listResp?.result?["tools"]?.arrayValue ?? []
        XCTAssertEqual(tools.count, 15)
        let toolNames = Set(tools.compactMap { $0["name"]?.stringValue })
        XCTAssertEqual(toolNames, [
            "browser_tabs",
            "browser_open",
            "browser_navigate",
            "browser_snapshot",
            "browser_click",
            "browser_type",
            "browser_eval",
            "browser_screenshot",
            "browser_press",
            "browser_wait",
            "browser_back",
            "browser_reload",
            "browser_logs",
            "browser_close",
            "browser_show_window",
        ])

        // 5. browser_open
        let openResp = await callTool(
            dispatcher,
            id: 3,
            name: "browser_open",
            arguments: ["url": .string("https://example.com/login"), "profile": .string("work")]
        )
        XCTAssertNil(openResp.isError)
        XCTAssertTrue(openResp.content.first?.text?.contains("tab_1") == true)
        XCTAssertTrue(openResp.content.first?.text?.contains("profile: work") == true)

        // 6. browser_snapshot -> epoch 1
        let snapResp = await callTool(
            dispatcher,
            id: 4,
            name: "browser_snapshot",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(snapResp.isError)
        let snapText = snapResp.content.first?.text ?? ""
        XCTAssertTrue(snapText.contains("[tab_1 | profile: work | epoch: 1]"))
        XCTAssertTrue(snapText.contains("@e1 [button] \"Sign in\""))

        // 7. browser_type + browser_click at current epoch (1) succeed
        let typeResp = await callTool(
            dispatcher,
            id: 5,
            name: "browser_type",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e2"),
                "text": .string("alice@example.com"),
                "epoch": .int(1),
                "submit": .bool(false),
            ]
        )
        XCTAssertNil(typeResp.isError)

        let clickResp = await callTool(
            dispatcher,
            id: 6,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e1"),
                "epoch": .int(1),
            ]
        )
        XCTAssertNil(clickResp.isError)
        XCTAssertTrue(clickResp.content.first?.text?.contains("Clicked @e1") == true)

        // 8. browser_navigate increments epoch to 2 -> stale click at epoch 1 MUST fail closed
        let navResp = await callTool(
            dispatcher,
            id: 7,
            name: "browser_navigate",
            arguments: [
                "tabId": .string("tab_1"),
                "url": .string("https://example.com/dashboard"),
            ]
        )
        XCTAssertNil(navResp.isError)
        XCTAssertTrue(navResp.content.first?.text?.contains("epoch: 2") == true)

        let staleClickResp = await callTool(
            dispatcher,
            id: 8,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "ref": .string("@e1"),
                "epoch": .int(1),
            ]
        )
        XCTAssertEqual(staleClickResp.isError, true)
        XCTAssertTrue(staleClickResp.content.first?.text?.contains("Stale snapshot epoch") == true)
        XCTAssertTrue(staleClickResp.content.first?.text?.contains("browser_snapshot") == true)

        // 9. browser_eval, browser_screenshot, browser_show_window
        let evalResp = await callTool(
            dispatcher,
            id: 9,
            name: "browser_eval",
            arguments: ["tabId": .string("tab_1"), "expression": .string("document.title")]
        )
        XCTAssertNil(evalResp.isError)
        XCTAssertTrue(evalResp.content.first?.text?.contains("document.title") == true)

        let shotResp = await callTool(
            dispatcher,
            id: 10,
            name: "browser_screenshot",
            arguments: ["tabId": .string("tab_1"), "path": .string("/tmp/test.png")]
        )
        XCTAssertNil(shotResp.isError)
        XCTAssertEqual(shotResp.content.first?.type, "image")
        XCTAssertEqual(shotResp.content.first?.mimeType, "image/png")

        let winResp = await callTool(
            dispatcher,
            id: 11,
            name: "browser_show_window",
            arguments: ["tabId": .string("tab_1"), "visible": .bool(true)]
        )
        XCTAssertNil(winResp.isError)
        XCTAssertEqual(winResp.content.first?.text, "Window shown")

        // 10. browser_close -> subsequent snapshot fails closed
        let closeResp = await callTool(
            dispatcher,
            id: 12,
            name: "browser_close",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(closeResp.isError)

        let afterCloseResp = await callTool(
            dispatcher,
            id: 13,
            name: "browser_snapshot",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertEqual(afterCloseResp.isError, true)
        XCTAssertTrue(afterCloseResp.content.first?.text?.contains("closed") == true)

        // Raw JSON round-trip & daemon command check
        let rawPayload = Data(#"{"jsonrpc":"2.0","id":99,"method":"ping"}"#.utf8)
        let rawReply = await dispatcher.handleJSON(rawPayload)
        XCTAssertNotNil(rawReply)
        let decodedReply = try JSONDecoder().decode(McpResponse.self, from: rawReply!)
        XCTAssertEqual(decodedReply.id, .int(99))
        XCTAssertNil(decodedReply.error)

        let health = await dispatcher.dispatchDaemonCommand(.health)
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.data?["status"]?.stringValue, "ok")

        let violations = await engine.invariants()
        XCTAssertTrue(violations.isEmpty, "Unexpected invariant violations: \(violations)")
    }

    func testV11ToolsAndDaemonCommands() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        _ = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: ["url": .string("https://example.com/app")]
        )
        await engine.seedDiagnostic(
            tabId: "tab_1",
            entry: DiagnosticEntry(
                timestampMs: 1000,
                kind: .consoleError,
                message: "TypeError: undefined",
                url: "https://example.com/app.js",
                status: nil
            )
        )

        // browser_snapshot with selector & max_elements
        let snapResp = await callTool(
            dispatcher,
            id: 2,
            name: "browser_snapshot",
            arguments: [
                "tabId": .string("tab_1"),
                "selector": .string("main"),
                "max_elements": .int(1),
            ]
        )
        XCTAssertNil(snapResp.isError)
        let snapText = snapResp.content.first?.text ?? ""
        XCTAssertTrue(snapText.contains("... 1 more elements (use --selector or --max-elements)"))
        XCTAssertTrue(snapText.contains("! 1 console error"))
        let capturedSelector = await engine.lastSnapshotSelector
        let capturedMax = await engine.lastSnapshotMaxElements
        XCTAssertEqual(capturedSelector, "main")
        XCTAssertEqual(capturedMax, 1)

        // browser_click with x/y coordinates
        let xyResp = await callTool(
            dispatcher,
            id: 3,
            name: "browser_click",
            arguments: [
                "tabId": .string("tab_1"),
                "x": .double(120.5),
                "y": .int(240),
            ]
        )
        XCTAssertNil(xyResp.isError)
        XCTAssertEqual(xyResp.content.first?.text, "Clicked (120.5, 240.0) on tab_1")

        // browser_press
        let pressResp = await callTool(
            dispatcher,
            id: 4,
            name: "browser_press",
            arguments: ["tabId": .string("tab_1"), "key": .string("Escape")]
        )
        XCTAssertNil(pressResp.isError)
        XCTAssertEqual(pressResp.content.first?.text, "Pressed Escape on tab_1")

        // browser_wait (matched)
        let waitResp = await callTool(
            dispatcher,
            id: 5,
            name: "browser_wait",
            arguments: [
                "tabId": .string("tab_1"),
                "selector": .string(".ready"),
                "text": .string("Loaded"),
                "timeout": .double(5.5),
            ]
        )
        XCTAssertNil(waitResp.isError)
        XCTAssertTrue(waitResp.content.first?.text?.contains("matched") == true)
        let waitTimeout = await engine.lastWaitTimeout
        XCTAssertEqual(waitTimeout, 5.5)

        // browser_back & browser_reload
        let backResp = await callTool(
            dispatcher,
            id: 6,
            name: "browser_back",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(backResp.isError)
        XCTAssertEqual(backResp.content.first?.text, "Navigated back on tab_1")

        let reloadResp = await callTool(
            dispatcher,
            id: 7,
            name: "browser_reload",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(reloadResp.isError)
        XCTAssertEqual(reloadResp.content.first?.text, "Reloaded tab_1")

        // browser_screenshot with annotate: true
        let shotResp = await callTool(
            dispatcher,
            id: 8,
            name: "browser_screenshot",
            arguments: ["tabId": .string("tab_1"), "annotate": .bool(true)]
        )
        XCTAssertNil(shotResp.isError)
        let wasAnnotated = await engine.lastScreenshotAnnotated
        XCTAssertTrue(wasAnnotated)

        // browser_logs (read without clearing, then clear)
        let logsResp1 = await callTool(
            dispatcher,
            id: 9,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1"), "clear": .bool(false)]
        )
        XCTAssertNil(logsResp1.isError)
        XCTAssertTrue(logsResp1.content.first?.text?.contains("TypeError: undefined") == true)

        let logsResp2 = await callTool(
            dispatcher,
            id: 10,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1"), "clear": .bool(true)]
        )
        XCTAssertNil(logsResp2.isError)
        XCTAssertTrue(logsResp2.content.first?.text?.contains("TypeError: undefined") == true)

        let logsResp3 = await callTool(
            dispatcher,
            id: 11,
            name: "browser_logs",
            arguments: ["tabId": .string("tab_1")]
        )
        XCTAssertNil(logsResp3.isError)
        XCTAssertEqual(logsResp3.content.first?.text, "No diagnostic logs.")

        // DaemonCommand dispatch for new commands
        let cmdXY = await dispatcher.dispatchDaemonCommand(.clickXY(tabId: "tab_1", x: 10, y: 20))
        XCTAssertTrue(cmdXY.ok)
        let cmdPress = await dispatcher.dispatchDaemonCommand(.press(tabId: "tab_1", key: "Enter"))
        XCTAssertTrue(cmdPress.ok)
        let cmdWait = await dispatcher.dispatchDaemonCommand(.wait(tabId: "tab_1", selector: ".ok", text: nil, timeoutSecs: 2.0))
        XCTAssertTrue(cmdWait.ok)
        XCTAssertEqual(cmdWait.data?["matched"]?.boolValue, true)
        let cmdBack = await dispatcher.dispatchDaemonCommand(.back(tabId: "tab_1"))
        XCTAssertTrue(cmdBack.ok)
        let cmdReload = await dispatcher.dispatchDaemonCommand(.reload(tabId: "tab_1"))
        XCTAssertTrue(cmdReload.ok)
        let cmdLogs = await dispatcher.dispatchDaemonCommand(.logs(tabId: "tab_1", clear: false))
        XCTAssertTrue(cmdLogs.ok)
        XCTAssertEqual(cmdLogs.data?.arrayValue?.count, 0)
    }

    func testEphemeralOpenAndBackwardCompatibleDaemonCommandDecoding() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        // browser_open with ephemeral: true creates an isolated ephemeral:<tabId> tab.
        let openEph = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: [
                "url": .string("https://ephemeral.example"),
                "ephemeral": .bool(true),
            ]
        )
        XCTAssertNil(openEph.isError)
        XCTAssertTrue(openEph.content.first?.text?.contains("profile: ephemeral:tab_1") == true)

        // browser_open with both profile and ephemeral: true returns invalidParams JSON-RPC error.
        let conflictReq = McpRequest(
            id: .int(2),
            method: "tools/call",
            params: .object([
                "name": .string("browser_open"),
                "arguments": .object([
                    "url": .string("https://example.com"),
                    "profile": .string("work"),
                    "ephemeral": .bool(true),
                ]),
            ])
        )
        let conflictResp = await dispatcher.handle(conflictReq)
        XCTAssertEqual(conflictResp?.error?.code, McpError.invalidParams)

        // Backward-compatible decoding: older clients omit the "ephemeral" key.
        let legacyJSON = Data(#"{"openTab":{"url":"https://legacy.example","profile":"work"}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(DaemonCommand.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy, .openTab(url: "https://legacy.example", profile: "work", ephemeral: nil))

        let legacyDispatch = await dispatcher.dispatchDaemonCommand(decodedLegacy)
        XCTAssertTrue(legacyDispatch.ok)
        XCTAssertEqual(legacyDispatch.data?["profile"]?.stringValue, "work")

        // New clients can pass "ephemeral": true.
        let ephJSON = Data(#"{"openTab":{"url":"https://new.example","ephemeral":true}}"#.utf8)
        let decodedEph = try JSONDecoder().decode(DaemonCommand.self, from: ephJSON)
        XCTAssertEqual(decodedEph, .openTab(url: "https://new.example", profile: nil, ephemeral: true))

        let ephDispatch = await dispatcher.dispatchDaemonCommand(decodedEph)
        XCTAssertTrue(ephDispatch.ok)
        XCTAssertTrue(ephDispatch.data?["profile"]?.stringValue?.hasPrefix("ephemeral:") == true)
    }

    func testShowWindowHandoffMessageWaitAndCodable() async throws {
        let engine = MockBrowserEngine()
        let dispatcher = McpDispatcher(engine: engine)

        _ = await callTool(
            dispatcher,
            id: 1,
            name: "browser_open",
            arguments: ["url": .string("https://dash.cloudflare.com"), "profile": .string("work")]
        )

        // 1. Round-trip encode/decode DaemonCommand.showWindow with message & wait.
        let showCmd = DaemonCommand.showWindow(
            tabId: "tab_1",
            visible: true,
            message: "Sign in as benzguo, then click Done",
            wait: true
        )
        let encoded = try JSONEncoder().encode(showCmd)
        let decoded = try JSONDecoder().decode(DaemonCommand.self, from: encoded)
        XCTAssertEqual(decoded, showCmd)

        // 2. Backward-compatible decoding when older clients omit message & wait.
        let legacyJSON = Data(#"{"showWindow":{"tabId":"tab_1","visible":true}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(DaemonCommand.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy, .showWindow(tabId: "tab_1", visible: true, message: nil, wait: nil))

        // 3. DaemonCommand dispatch with wait: true returns structured HandoffResult JSON.
        let waitRes = await dispatcher.dispatchDaemonCommand(showCmd)
        XCTAssertTrue(waitRes.ok)
        XCTAssertEqual(waitRes.data?["status"]?.stringValue, "done")
        XCTAssertEqual(waitRes.data?["tabId"]?.stringValue, "tab_1")
        XCTAssertEqual(waitRes.data?["url"]?.stringValue, "https://dash.cloudflare.com")
        XCTAssertEqual(waitRes.data?["title"]?.stringValue, "Loaded: https://dash.cloudflare.com")
        let capturedMessage = await engine.lastShowMessage
        let capturedWaited = await engine.lastShowWaited
        XCTAssertEqual(capturedMessage, "Sign in as benzguo, then click Done")
        XCTAssertTrue(capturedWaited)

        // 4. MCP browser_show_window with message + wait returns structured JSON (cancelled path).
        await engine.setNextHandoffStatus("cancelled")
        let mcpWaitResp = await callTool(
            dispatcher,
            id: 2,
            name: "browser_show_window",
            arguments: [
                "tabId": .string("tab_1"),
                "message": .string("Complete 2FA for benzguo, then click Done"),
                "wait": .bool(true),
            ]
        )
        XCTAssertNil(mcpWaitResp.isError)
        let jsonText = mcpWaitResp.content.first?.text ?? ""
        let handoff = try JSONDecoder().decode(HandoffResult.self, from: Data(jsonText.utf8))
        XCTAssertEqual(handoff.status, "cancelled")
        XCTAssertEqual(handoff.tabId, "tab_1")
        XCTAssertEqual(handoff.url, "https://dash.cloudflare.com")

        // 5. Verify tools/list schema exposes message & wait on browser_show_window.
        let listResp = await dispatcher.handle(McpRequest(id: .int(3), method: "tools/list"))
        let tools = listResp?.result?["tools"]?.arrayValue ?? []
        let showTool = tools.first { $0["name"]?.stringValue == "browser_show_window" }
        let props = showTool?["inputSchema"]?["properties"]?.objectValue
        XCTAssertNotNil(props?["message"])
        XCTAssertNotNil(props?["wait"])
    }

    private func callTool(
        _ dispatcher: McpDispatcher,
        id: Int64,
        name: String,
        arguments: [String: JSONValue]
    ) async -> McpCallToolResult {
        let req = McpRequest(
            id: .int(id),
            method: "tools/call",
            params: .object([
                "name": .string(name),
                "arguments": .object(arguments),
            ])
        )
        guard let resp = await dispatcher.handle(req),
              let resultValue = resp.result,
              let data = try? JSONEncoder().encode(resultValue),
              let decoded = try? JSONDecoder().decode(McpCallToolResult.self, from: data)
        else {
            XCTFail("Failed to decode McpCallToolResult for tool \(name)")
            return .text("decode failure", isError: true)
        }
        return decoded
    }
}
