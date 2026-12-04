import Foundation
import VaporBrowserCore
import XCTest

/// In-memory `BrowserEngine` backed by `BrowserSessionLedger` for headless MCP testing.
actor MockBrowserEngine: BrowserEngine {
    private var ledger = BrowserSessionLedger()
    private var windowVisible = false

    func listTabs(profile: String?) async throws -> [BrowserTabInfo] {
        ledger.listTabs(profile: profile).map(BrowserTabInfo.init(record:))
    }

    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo {
        let record = try ledger.openTab(profile: profile, url: url, title: "Loaded: \(url)")
        return BrowserTabInfo(record: record)
    }

    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo {
        let record = try ledger.navigate(tabId: tabId, url: url)
        return BrowserTabInfo(record: record)
    }

    func snapshot(tabId: String) async throws -> PageSnapshot {
        guard let existing = ledger.tab(for: tabId) else {
            if ledger.closedTabs.contains(tabId) {
                throw SessionError.tabClosed(tabId: tabId)
            }
            throw SessionError.tabNotFound(tabId: tabId)
        }
        let elements = [
            SnapshotElement(ref: "@e1", role: "button", name: "Sign in", selector: "#signin", tag: "button"),
            SnapshotElement(ref: "@e2", role: "textbox", name: "Email", selector: "input[name=\"email\"]", tag: "input", value: ""),
        ]
        let updated = try ledger.recordSnapshot(
            tabId: tabId,
            url: existing.url,
            title: "Page for \(existing.url)",
            refs: elements.map(\.ref)
        )
        return PageSnapshot(
            tabId: updated.tabId,
            profile: updated.profile,
            url: updated.url,
            title: updated.title,
            epoch: updated.epoch,
            elements: elements,
            textPreview: "Mock body for \(updated.url)"
        )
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
        guard ledger.tab(for: tabId) != nil else {
            throw ledger.closedTabs.contains(tabId)
                ? SessionError.tabClosed(tabId: tabId)
                : SessionError.tabNotFound(tabId: tabId)
        }
        return BrowserScreenshotResult(
            tabId: tabId,
            mimeType: "image/png",
            base64Data: "iVBORw0KGgo=",
            savedPath: path
        )
    }

    func closeTab(tabId: String) async throws -> BrowserTabInfo {
        let record = try ledger.closeTab(tabId: tabId)
        return BrowserTabInfo(record: record)
    }

    func showWindow(tabId: String?, visible: Bool) async throws -> String {
        windowVisible = visible
        return visible ? "Window shown" : "Window hidden"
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

        // 2. notifications/initialized (no response)
        let notifResp = await dispatcher.handle(McpRequest(id: nil, method: "notifications/initialized"))
        XCTAssertNil(notifResp)

        // 3. ping
        let pingResp = await dispatcher.handle(McpRequest(id: .string("p1"), method: "ping"))
        XCTAssertEqual(pingResp?.id, .string("p1"))
        XCTAssertNil(pingResp?.error)

        // 4. tools/list verifies all 10 canonical tools
        let listResp = await dispatcher.handle(McpRequest(id: .int(2), method: "tools/list"))
        let tools = listResp?.result?["tools"]?.arrayValue ?? []
        XCTAssertEqual(tools.count, 10)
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
