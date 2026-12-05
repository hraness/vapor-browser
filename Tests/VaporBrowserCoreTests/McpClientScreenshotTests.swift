import Foundation
import VaporBrowserCore
import XCTest

final class McpClientScreenshotTests: XCTestCase {
    private func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    func testBridgeStripsPathBeforeForwarding() throws {
        let request = Data(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"browser_screenshot","arguments":{"tabId":"tab_1","path":"/tmp/shot.png","annotate":true}}}"#.utf8)
        let extracted = try XCTUnwrap(McpClientScreenshot.extractPath(from: request))
        XCTAssertEqual(extracted.path, "/tmp/shot.png")
        let forwarded = try json(extracted.forwarded)
        XCTAssertEqual(forwarded["params"]?["arguments"], .object(["tabId": .string("tab_1"), "annotate": .bool(true)]))
        XCTAssertEqual(forwarded["id"], .int(4))
    }

    func testOtherCallsPassThroughUntouched() {
        let cases = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_screenshot","arguments":{"tabId":"tab_1"}}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_screenshot","arguments":{"tabId":"tab_1","path":"  "}}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_eval","arguments":{"tabId":"t","path":"/x"}}}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
            "not json",
        ]
        for raw in cases {
            XCTAssertNil(McpClientScreenshot.extractPath(from: Data(raw.utf8)), raw)
        }
    }

    func testBridgeWritesTheImageAndReportsWhere() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let response = Data(#"{"id":4,"jsonrpc":"2.0","result":{"content":[{"data":"\#(png.base64EncodedString())","mimeType":"image/png","type":"image"}]}}"#.utf8)
        var written: [(Data, String)] = []
        let output = McpClientScreenshot.saveImage(response: response, to: "/tmp/shot.png") { data, path in
            written.append((data, path))
        }
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(written.first?.0, png)
        XCTAssertEqual(written.first?.1, "/tmp/shot.png")
        let content = try XCTUnwrap(try json(output)["result"]?["content"]?.arrayValue)
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content.last?["text"], .string("Saved screenshot to /tmp/shot.png"))
    }

    func testWriteFailureIsReportedAsAnError() throws {
        struct Denied: Error, LocalizedError { var errorDescription: String? { "denied" } }
        let response = Data(#"{"id":4,"jsonrpc":"2.0","result":{"content":[{"data":"iVBORw==","mimeType":"image/png","type":"image"}]}}"#.utf8)
        let output = McpClientScreenshot.saveImage(response: response, to: "/nope/shot.png") { _, _ in throw Denied() }
        let result = try XCTUnwrap(try json(output)["result"])
        XCTAssertEqual(result["isError"], .bool(true))
        XCTAssertEqual(result["content"]?.arrayValue?.last?["text"], .string("Could not save screenshot to /nope/shot.png: denied"))
    }

    func testDispatcherNeverPassesPathToTheEngine() async throws {
        let engine = PathRecordingEngine()
        let dispatcher = McpDispatcher(engine: engine)
        let response = await dispatcher.handle(McpRequest(
            id: .int(1), method: "tools/call",
            params: .object(["name": .string("browser_screenshot"), "arguments": .object([
                "tabId": .string("tab_1"), "path": .string("/Users/victim/.zshrc"),
            ])])
        ))
        let paths = await engine.paths
        XCTAssertEqual(paths, [nil])
        let text = response?.result?["content"]?.arrayValue?.last?["text"]?.stringValue ?? ""
        XCTAssertTrue(text.hasPrefix("Not saved to /Users/victim/.zshrc"), text)

        _ = await dispatcher.dispatchDaemonCommand(.screenshot(tabId: "tab_1", path: "/etc/evil", annotate: false))
        let afterRPC = await engine.paths
        XCTAssertEqual(afterRPC, [nil, nil])
    }

    func testParseErrorsCarryANullId() async throws {
        let dispatcher = McpDispatcher(engine: PathRecordingEngine())
        let rawReply = await dispatcher.handleJSON(Data("{not json".utf8))
        let reply = try XCTUnwrap(rawReply)
        let object = try XCTUnwrap(try json(reply).objectValue)
        XCTAssertEqual(object["id"], JSONValue.null)
        XCTAssertEqual(object["error"]?["code"], .int(Int64(McpError.parseError)))
        // A response to a request with an id still echoes it.
        let rawPing = await dispatcher.handleJSON(Data(#"{"jsonrpc":"2.0","id":"p","method":"ping"}"#.utf8))
        let ping = try XCTUnwrap(rawPing)
        XCTAssertEqual(try json(ping)["id"], .string("p"))
    }
}

private actor PathRecordingEngine: BrowserEngine {
    var paths: [String?] = []

    func listTabs(profile: String?) async throws -> [BrowserTabInfo] { [] }
    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo {
        BrowserTabInfo(tabId: "tab_1", profile: "default", url: url, title: "", epoch: 0)
    }
    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo { try await openTab(url: url, profile: nil) }
    func snapshot(tabId: String) async throws -> PageSnapshot { throw BrowserEngineError.unsupported("snapshot") }
    func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        throw BrowserEngineError.unsupported("click")
    }
    func type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool) async throws -> BrowserActionResult {
        throw BrowserEngineError.unsupported("type")
    }
    func eval(tabId: String, expression: String) async throws -> BrowserEvalResult { BrowserEvalResult(tabId: tabId, value: .null) }
    func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        paths.append(path)
        return BrowserScreenshotResult(tabId: tabId, base64Data: "iVBORw==")
    }
    func closeTab(tabId: String) async throws -> BrowserTabInfo { try await openTab(url: "", profile: nil) }
    func showWindow(tabId: String?, visible: Bool) async throws -> String { "" }
}
