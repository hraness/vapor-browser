import Foundation

// MARK: - Sendable JSON Value

/// A strongly-typed, Swift 6 `Sendable` representation of arbitrary JSON values.
public enum JSONValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d.rounded() == d: return Int64(d)
        default: return nil
        }
    }

    public var uint64Value: UInt64? {
        guard let i = intValue, i >= 0 else { return nil }
        return UInt64(i)
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self {
            return dict[key]
        }
        return nil
    }

    /// Encodes any `Encodable` value into a `JSONValue`.
    public static func fromEncodable<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let b):
            try container.encode(b)
        case .int(let i):
            try container.encode(i)
        case .double(let d):
            try container.encode(d)
        case .string(let s):
            try container.encode(s)
        case .array(let a):
            try container.encode(a)
        case .object(let o):
            try container.encode(o)
        }
    }
}

// MARK: - MCP JSON-RPC 2.0 Wire Types

/// JSON-RPC 2.0 request/response identifier (string or integer).
public enum JSONRPCId: Equatable, Hashable, Sendable, Codable {
    case int(Int64)
    case string(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.typeMismatch(
                JSONRPCId.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "JSON-RPC id must be an integer or string"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let i):
            try container.encode(i)
        case .string(let s):
            try container.encode(s)
        }
    }
}

public struct McpRequest: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCId?
    public let method: String
    public let params: JSONValue?

    public init(
        jsonrpc: String = "2.0",
        id: JSONRPCId? = nil,
        method: String,
        params: JSONValue? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct McpError: Codable, Equatable, Sendable {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603

    public let code: Int
    public let message: String
    public let data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

public struct McpResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: JSONRPCId?
    public let result: JSONValue?
    public let error: McpError?

    public init(
        jsonrpc: String = "2.0",
        id: JSONRPCId?,
        result: JSONValue? = nil,
        error: McpError? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.result = result
        self.error = error
    }

    public static func success(id: JSONRPCId?, result: JSONValue) -> McpResponse {
        McpResponse(id: id, result: result, error: nil)
    }

    public static func failure(id: JSONRPCId?, error: McpError) -> McpResponse {
        McpResponse(id: id, result: nil, error: error)
    }

    private enum CodingKeys: String, CodingKey {
        case jsonrpc, id, result, error
    }

    /// A JSON-RPC 2.0 response always carries `id`; it is `null` when the request's id could not be
    /// read (a parse error or an invalid request).
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(jsonrpc, forKey: .jsonrpc)
        if let id {
            try container.encode(id, forKey: .id)
        } else {
            try container.encodeNil(forKey: .id)
        }
        try container.encodeIfPresent(result, forKey: .result)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

public struct McpToolDefinition: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public struct McpContentBlock: Codable, Equatable, Sendable {
    public let type: String
    public let text: String?
    public let data: String?
    public let mimeType: String?

    public init(type: String, text: String? = nil, data: String? = nil, mimeType: String? = nil) {
        self.type = type
        self.text = text
        self.data = data
        self.mimeType = mimeType
    }

    public static func text(_ text: String) -> McpContentBlock {
        McpContentBlock(type: "text", text: text)
    }

    public static func image(base64Data: String, mimeType: String = "image/png") -> McpContentBlock {
        McpContentBlock(type: "image", data: base64Data, mimeType: mimeType)
    }
}

public struct McpCallToolResult: Codable, Equatable, Sendable {
    public let content: [McpContentBlock]
    public let isError: Bool?

    public init(content: [McpContentBlock], isError: Bool? = nil) {
        self.content = content
        self.isError = isError
    }

    public static func text(_ text: String, isError: Bool = false) -> McpCallToolResult {
        McpCallToolResult(content: [.text(text)], isError: isError ? true : nil)
    }
}

// MARK: - Canonical MCP Tool Catalog

/// Returns the 15 canonical agent-friendly MCP tools exposed by `vapor-browser`.
public func mcpToolDefinitions() -> [McpToolDefinition] {
    [
        McpToolDefinition(
            name: "browser_tabs",
            description: "List open browser tabs, optionally filtered by profile.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "profile": .object([
                        "type": .string("string"),
                        "description": .string("Optional profile name filter (e.g. 'default', 'work', 'claude:hraness')."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_open",
            description: "Open a new browser tab bound to an isolated persistent WebKit profile or a disposable ephemeral store.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Initial URL to load (defaults to 'about:blank')."),
                    ]),
                    "profile": .object([
                        "type": .string("string"),
                        "description": .string("Profile name for cookie/storage isolation (defaults to 'default'). Mutually exclusive with ephemeral: true."),
                    ]),
                    "ephemeral": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, open the tab with a disposable non-persistent WebKit store (mutually exclusive with profile)."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_navigate",
            description: "Navigate an existing tab to a new URL. Increments the tab snapshot epoch and invalidates prior refs.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier returned by browser_open or browser_tabs."),
                    ]),
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Destination URL to load."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("url")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_snapshot",
            description: "Capture a compact, token-efficient interactive element tree (@e1, @e2, ...) and monotonic snapshot epoch for a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "selector": .object([
                        "type": .string("string"),
                        "description": .string("Optional CSS selector to scope the snapshot to a subtree (e.g. 'main' or '#form')."),
                    ]),
                    "max_elements": .object([
                        "type": .string("integer"),
                        "description": .string("Optional maximum number of interactive elements to include (default 150)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_click",
            description: "Click an element ref (e.g. '@e1') at a specific snapshot epoch, or click viewport coordinates (x, y). Fails closed if the epoch is stale.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "ref": .object([
                        "type": .string("string"),
                        "description": .string("Element reference from the latest browser_snapshot, e.g. '@e1'."),
                    ]),
                    "epoch": .object([
                        "type": .string("integer"),
                        "description": .string("Snapshot epoch from browser_snapshot to guard against stale DOM actions."),
                    ]),
                    "x": .object([
                        "type": .string("number"),
                        "description": .string("Viewport X coordinate for coordinate-based click (must be paired with y)."),
                    ]),
                    "y": .object([
                        "type": .string("number"),
                        "description": .string("Viewport Y coordinate for coordinate-based click (must be paired with x)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_type",
            description: "Type text into an input/textbox ref captured at a specific snapshot epoch, optionally submitting.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "ref": .object([
                        "type": .string("string"),
                        "description": .string("Element reference from the latest browser_snapshot, e.g. '@e2'."),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Text value to type into the element."),
                    ]),
                    "epoch": .object([
                        "type": .string("integer"),
                        "description": .string("Snapshot epoch from browser_snapshot."),
                    ]),
                    "submit": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to press Enter / submit the enclosing form after typing (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("ref"), .string("text"), .string("epoch")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_eval",
            description: "Evaluate a JavaScript expression inside the target tab and return its JSON-serializable result.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "expression": .object([
                        "type": .string("string"),
                        "description": .string("JavaScript expression or IIFE to evaluate."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("expression")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_screenshot",
            description: "Capture a PNG screenshot of the target tab, optionally overlaying @eN ref badges. The image is returned in the response; the daemon never writes files.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "path": .object([
                        "type": .string("string"),
                        "description": .string("Optional file path for the PNG on the machine running the `vapor-browser mcp` stdio bridge, which writes it there. The daemon itself never writes files and ignores this over HTTP."),
                    ]),
                    "annotate": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to overlay @eN ref badges on interactive elements during capture (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_press",
            description: "Dispatch a keyboard key press (e.g. 'Enter', 'Escape', 'Tab', 'ArrowDown') to the active element in a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "key": .object([
                        "type": .string("string"),
                        "description": .string("DOM KeyboardEvent.key value, e.g. 'Enter', 'Escape', 'Tab'."),
                    ]),
                ]),
                "required": .array([.string("tabId"), .string("key")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_wait",
            description: "Wait until a CSS selector appears and/or text is visible in the tab, up to timeout seconds.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "selector": .object([
                        "type": .string("string"),
                        "description": .string("Optional CSS selector that must match an element."),
                    ]),
                    "text": .object([
                        "type": .string("string"),
                        "description": .string("Optional substring that must appear in document.body.innerText."),
                    ]),
                    "timeout": .object([
                        "type": .string("number"),
                        "description": .string("Maximum seconds to wait before timing out (default 10)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_back",
            description: "Navigate backward in the target tab's session history.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_reload",
            description: "Reload the current page in the target tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_logs",
            description: "Read passive diagnostic logs (console errors/warnings, uncaught page errors, failed network requests, dialogs) for a tab.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier."),
                    ]),
                    "clear": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether to clear the tab's diagnostic buffer after reading (default false)."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_close",
            description: "Close an open browser tab and release its resources.",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Target tab identifier to close."),
                    ]),
                ]),
                "required": .array([.string("tabId")]),
                "additionalProperties": .bool(false),
            ])
        ),
        McpToolDefinition(
            name: "browser_show_window",
            description: "Show or hide the interactive WebKit browser window with a human handoff action footer (e.g. for human sign-in, 2FA, CAPTCHA, or visual inspection).",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tabId": .object([
                        "type": .string("string"),
                        "description": .string("Optional tab identifier to focus when showing the window."),
                    ]),
                    "visible": .object([
                        "type": .string("boolean"),
                        "description": .string("Whether the window should be shown (true) or hidden (false). Defaults to true."),
                    ]),
                    "message": .object([
                        "type": .string("string"),
                        "description": .string("Clear, specific 1-sentence instruction shown in the native handoff footer telling the human what to do."),
                    ]),
                    "wait": .object([
                        "type": .string("boolean"),
                        "description": .string("When true, wait for Return to agent (done, page stays open), or Cancel/close (cancelled, window hides), and return structured JSON { status, tabId, url, title }."),
                    ]),
                ]),
                "additionalProperties": .bool(false),
            ])
        ),
    ]
}

// MARK: - Daemon HTTP / RPC Protocol Types

/// Typed command sent between CLI / stdio MCP bridge and the local `vapor-browser` daemon.
public enum DaemonCommand: Codable, Equatable, Sendable {
    case health
    case listTabs(profile: String?)
    /// `keepOpenOnTimeout`: when the page is still loading after the timeout, return the tab instead
    /// of closing it (used by `login`, which shows the window either way). A load that fails is
    /// always closed.
    case openTab(url: String, profile: String?, ephemeral: Bool? = nil, keepOpenOnTimeout: Bool? = nil)
    case navigate(tabId: String, url: String)
    case snapshot(tabId: String, selector: String? = nil, maxElements: Int? = nil)
    case click(tabId: String, ref: String, epoch: UInt64)
    case clickXY(tabId: String, x: Double, y: Double)
    case type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool)
    case eval(tabId: String, expression: String)
    case screenshot(tabId: String, path: String?, annotate: Bool = false)
    case press(tabId: String, key: String)
    case wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double = 10.0)
    case back(tabId: String)
    case reload(tabId: String)
    case logs(tabId: String, clear: Bool = false)
    case closeTab(tabId: String)
    case showWindow(tabId: String?, visible: Bool, message: String? = nil, wait: Bool? = nil)
}

/// Typed response returned by the local `vapor-browser` daemon.
public struct DaemonResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let data: JSONValue?
    public let error: String?

    public init(ok: Bool, data: JSONValue? = nil, error: String? = nil) {
        self.ok = ok
        self.data = data
        self.error = error
    }

    public static func success(_ data: JSONValue) -> DaemonResult {
        DaemonResult(ok: true, data: data, error: nil)
    }

    public static func failure(_ message: String) -> DaemonResult {
        DaemonResult(ok: false, data: nil, error: message)
    }
}

// MARK: - BrowserEngine Protocol & Result Types

public struct BrowserTabInfo: Codable, Equatable, Sendable {
    public let tabId: String
    public let profile: String
    public let url: String
    public let title: String
    public let epoch: UInt64
    /// Set when the tab was kept despite a problem, e.g. a load that timed out after the page committed.
    public let warning: String?

    public init(tabId: String, profile: String, url: String, title: String, epoch: UInt64, warning: String? = nil) {
        self.tabId = tabId
        self.profile = profile
        self.url = url
        self.title = title
        self.epoch = epoch
        self.warning = warning
    }

    public init(record: TabRecord) {
        self.tabId = record.tabId
        self.profile = record.profile
        self.url = record.url
        self.title = record.title
        self.epoch = record.epoch
        self.warning = nil
    }
}

public struct BrowserActionResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let ref: String
    public let epoch: UInt64
    public let message: String

    public init(tabId: String, ref: String, epoch: UInt64, message: String) {
        self.tabId = tabId
        self.ref = ref
        self.epoch = epoch
        self.message = message
    }
}

public struct BrowserEvalResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let value: JSONValue

    public init(tabId: String, value: JSONValue) {
        self.tabId = tabId
        self.value = value
    }
}

public struct BrowserScreenshotResult: Codable, Equatable, Sendable {
    public let tabId: String
    public let mimeType: String
    public let base64Data: String
    public let savedPath: String?

    public init(
        tabId: String,
        mimeType: String = "image/png",
        base64Data: String,
        savedPath: String? = nil
    ) {
        self.tabId = tabId
        self.mimeType = mimeType
        self.base64Data = base64Data
        self.savedPath = savedPath
    }
}

/// Structured outcome returned when a human completes or cancels an interactive handoff (`login` or `show --wait`).
public struct HandoffResult: Codable, Equatable, Sendable {
    public let status: String
    public let tabId: String
    public let url: String
    public let title: String

    public init(status: String, tabId: String, url: String, title: String) {
        self.status = status
        self.tabId = tabId
        self.url = url
        self.title = title
    }
}

/// Default human-facing instruction messages displayed in the native handoff footer.
public enum HandoffDefaults {
    public static let loginMessage = "Sign in, then choose Return to agent."
    public static let showMessage = "Review this page, then choose Return to agent."
}

/// Errors thrown by default `BrowserEngine` extension methods when a backend does not implement an optional v1.1 capability.
public enum BrowserEngineError: Error, LocalizedError, Equatable, Sendable {
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let operation):
            return "Operation '\(operation)' is not supported by this browser engine"
        }
    }
}

/// Async backend abstraction for `vapor-browser`.
/// Enables full MCP & daemon testing against an in-memory mock engine without GUI windows.
public protocol BrowserEngine: Sendable {
    func listTabs(profile: String?) async throws -> [BrowserTabInfo]
    func openTab(url: String, profile: String?) async throws -> BrowserTabInfo
    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo
    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool) async throws -> BrowserTabInfo
    func navigate(tabId: String, url: String) async throws -> BrowserTabInfo
    func snapshot(tabId: String) async throws -> PageSnapshot
    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot
    func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult
    func clickXY(tabId: String, x: Double, y: Double) async throws -> String
    func type(tabId: String, ref: String, text: String, epoch: UInt64, submit: Bool) async throws -> BrowserActionResult
    func eval(tabId: String, expression: String) async throws -> BrowserEvalResult
    func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult
    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult
    func press(tabId: String, key: String) async throws -> String
    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool
    func back(tabId: String) async throws -> String
    func reload(tabId: String) async throws -> String
    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry]
    func closeTab(tabId: String) async throws -> BrowserTabInfo
    func showWindow(tabId: String?, visible: Bool) async throws -> String
    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String
    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult
}

public extension BrowserEngine {
    func openTab(url: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile)
    }

    func openTab(url: String, profile: String?, ephemeral: Bool, keepOpenOnTimeout: Bool) async throws -> BrowserTabInfo {
        try await openTab(url: url, profile: profile, ephemeral: ephemeral)
    }

    func snapshot(tabId: String, selector: String?, maxElements: Int?) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId)
    }

    func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        throw BrowserEngineError.unsupported("clickXY")
    }

    func screenshot(tabId: String, path: String?, annotate: Bool) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path)
    }

    func press(tabId: String, key: String) async throws -> String {
        throw BrowserEngineError.unsupported("press")
    }

    func wait(tabId: String, selector: String?, text: String?, timeoutSecs: Double) async throws -> Bool {
        throw BrowserEngineError.unsupported("wait")
    }

    func back(tabId: String) async throws -> String {
        throw BrowserEngineError.unsupported("back")
    }

    func reload(tabId: String) async throws -> String {
        throw BrowserEngineError.unsupported("reload")
    }

    func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        []
    }

    func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        try await showWindow(tabId: tabId, visible: visible)
    }

    func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        _ = try await showWindow(tabId: tabId, visible: true, message: message)
        let tabs = try await listTabs(profile: nil)
        let tab = tabId.flatMap { id in tabs.first(where: { $0.tabId == id }) } ?? tabs.last
        return HandoffResult(
            status: "done",
            tabId: tab?.tabId ?? tabId ?? "",
            url: tab?.url ?? "",
            title: tab?.title ?? ""
        )
    }
}

// MARK: - MCP JSON-RPC 2.0 Dispatcher

/// Pure MCP JSON-RPC 2.0 & Daemon command dispatcher backed by any `BrowserEngine`.
public struct McpDispatcher: Sendable {
    public let engine: any BrowserEngine
    public let serverName: String
    public let serverVersion: String
    public let protocolVersion: String

    public init(
        engine: any BrowserEngine,
        serverName: String = "vapor-browser",
        serverVersion: String = VaporBrowserVersion.current,
        protocolVersion: String = "2024-11-05"
    ) {
        self.engine = engine
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
    }

    /// Handles a single JSON-RPC 2.0 request. Returns `nil` for notifications (no response required).
    public func handle(_ request: McpRequest) async -> McpResponse? {
        guard request.jsonrpc == "2.0" else {
            return .failure(
                id: request.id,
                error: McpError(code: McpError.invalidRequest, message: "Unsupported jsonrpc version '\(request.jsonrpc)'")
            )
        }

        switch request.method {
        case "initialize":
            let result: JSONValue = .object([
                "protocolVersion": .string(protocolVersion),
                "capabilities": .object([
                    "tools": .object([:]),
                ]),
                "serverInfo": .object([
                    "name": .string(serverName),
                    "version": .string(serverVersion),
                ]),
            ])
            return .success(id: request.id, result: result)

        case "notifications/initialized", "notifications/cancelled":
            // Notifications have no response.
            return nil

        case "ping":
            return .success(id: request.id, result: .object([:]))

        case "tools/list":
            do {
                let encodedTools = try JSONValue.fromEncodable(mcpToolDefinitions())
                return .success(id: request.id, result: .object(["tools": encodedTools]))
            } catch {
                return .failure(
                    id: request.id,
                    error: McpError(code: McpError.internalError, message: error.localizedDescription)
                )
            }

        case "tools/call":
            return await handleToolCall(id: request.id, params: request.params)

        default:
            if request.id == nil {
                // Unknown notification — ignore per JSON-RPC 2.0.
                return nil
            }
            return .failure(
                id: request.id,
                error: McpError(code: McpError.methodNotFound, message: "Method not found: \(request.method)")
            )
        }
    }

    /// Decodes a raw JSON-RPC 2.0 UTF-8 payload, dispatches it, and encodes the response (if any).
    public func handleJSON(_ data: Data) async -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let request: McpRequest
        do {
            request = try JSONDecoder().decode(McpRequest.self, from: data)
        } catch {
            let errResponse = McpResponse.failure(
                id: nil,
                error: McpError(code: McpError.parseError, message: "Invalid JSON-RPC payload: \(error.localizedDescription)")
            )
            return try? encoder.encode(errResponse)
        }

        guard let response = await handle(request) else {
            return nil
        }
        return try? encoder.encode(response)
    }

    /// Dispatches a typed `DaemonCommand` directly against the configured `BrowserEngine`.
    public func dispatchDaemonCommand(_ command: DaemonCommand) async -> DaemonResult {
        do {
            switch command {
            case .health:
                return .success(.object([
                    "status": .string("ok"),
                    "server": .string(serverName),
                    "version": .string(serverVersion),
                ]))
            case .listTabs(let profile):
                let tabs = try await engine.listTabs(profile: profile)
                return .success(try JSONValue.fromEncodable(tabs))
            case .openTab(let url, let profile, let ephemeral, let keepOpenOnTimeout):
                let isEphemeral = ephemeral ?? false
                if isEphemeral,
                   let profile,
                   !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return .failure("Cannot specify both 'profile' and 'ephemeral: true'; they are mutually exclusive.")
                }
                let tab = try await engine.openTab(
                    url: url, profile: profile, ephemeral: isEphemeral,
                    keepOpenOnTimeout: keepOpenOnTimeout ?? false
                )
                return .success(try JSONValue.fromEncodable(tab))
            case .navigate(let tabId, let url):
                let tab = try await engine.navigate(tabId: tabId, url: url)
                return .success(try JSONValue.fromEncodable(tab))
            case .snapshot(let tabId, let selector, let maxElements):
                let snap = try await engine.snapshot(tabId: tabId, selector: selector, maxElements: maxElements)
                return .success(try JSONValue.fromEncodable(snap))
            case .click(let tabId, let ref, let epoch):
                let res = try await engine.click(tabId: tabId, ref: ref, epoch: epoch)
                return .success(try JSONValue.fromEncodable(res))
            case .clickXY(let tabId, let x, let y):
                let msg = try await engine.clickXY(tabId: tabId, x: x, y: y)
                return .success(.object(["message": .string(msg)]))
            case .type(let tabId, let ref, let text, let epoch, let submit):
                let res = try await engine.type(tabId: tabId, ref: ref, text: text, epoch: epoch, submit: submit)
                return .success(try JSONValue.fromEncodable(res))
            case .eval(let tabId, let expression):
                let res = try await engine.eval(tabId: tabId, expression: expression)
                return .success(try JSONValue.fromEncodable(res))
            case .screenshot(let tabId, _, let annotate):
                // The daemon never writes files; the CLI saves `--out` locally.
                let res = try await engine.screenshot(tabId: tabId, path: nil, annotate: annotate)
                return .success(try JSONValue.fromEncodable(res))
            case .press(let tabId, let key):
                let msg = try await engine.press(tabId: tabId, key: key)
                return .success(.object(["message": .string(msg)]))
            case .wait(let tabId, let selector, let text, let timeoutSecs):
                let matched = try await engine.wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeoutSecs)
                return .success(.object(["matched": .bool(matched)]))
            case .back(let tabId):
                let msg = try await engine.back(tabId: tabId)
                return .success(.object(["message": .string(msg)]))
            case .reload(let tabId):
                let msg = try await engine.reload(tabId: tabId)
                return .success(.object(["message": .string(msg)]))
            case .logs(let tabId, let clear):
                let entries = try await engine.logs(tabId: tabId, clear: clear)
                return .success(try JSONValue.fromEncodable(entries))
            case .closeTab(let tabId):
                let tab = try await engine.closeTab(tabId: tabId)
                return .success(try JSONValue.fromEncodable(tab))
            case .showWindow(let tabId, let visible, let message, let wait):
                if visible && (wait == true) {
                    let handoff = try await engine.showWindowAndWait(tabId: tabId, message: message)
                    return .success(try JSONValue.fromEncodable(handoff))
                }
                let msg = try await engine.showWindow(tabId: tabId, visible: visible, message: message)
                return .success(.object(["message": .string(msg)]))
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Tool Dispatch

    private func handleToolCall(id: JSONRPCId?, params: JSONValue?) async -> McpResponse {
        guard let name = params?["name"]?.stringValue else {
            return .failure(
                id: id,
                error: McpError(code: McpError.invalidParams, message: "Missing required parameter 'name'")
            )
        }
        let args = params?["arguments"]?.objectValue ?? [:]

        let toolResult: McpCallToolResult
        do {
            toolResult = try await executeTool(name: name, args: args)
        } catch let paramError as ToolParamError {
            return .failure(
                id: id,
                error: McpError(code: McpError.invalidParams, message: paramError.localizedDescription)
            )
        } catch {
            toolResult = .text(error.localizedDescription, isError: true)
        }

        do {
            let encoded = try JSONValue.fromEncodable(toolResult)
            return .success(id: id, result: encoded)
        } catch {
            return .failure(
                id: id,
                error: McpError(code: McpError.internalError, message: error.localizedDescription)
            )
        }
    }

    private func executeTool(name: String, args: [String: JSONValue]) async throws -> McpCallToolResult {
        switch name {
        case "browser_tabs":
            let profile = args["profile"]?.stringValue
            let tabs = try await engine.listTabs(profile: profile)
            if tabs.isEmpty {
                return .text("No open tabs.")
            }
            let lines = tabs.map { tab in
                "[\(tab.tabId) | profile: \(tab.profile) | epoch: \(tab.epoch)] \(tab.title.isEmpty ? "(untitled)" : tab.title) — \(tab.url)"
            }
            return .text(lines.joined(separator: "\n"))

        case "browser_open":
            let url = args["url"]?.stringValue ?? "about:blank"
            let profile = args["profile"]?.stringValue
            let ephemeral: Bool
            if let rawEphemeral = args["ephemeral"] {
                guard let b = rawEphemeral.boolValue else {
                    throw ToolParamError.missingOrInvalid("ephemeral", expected: "boolean")
                }
                ephemeral = b
            } else {
                ephemeral = false
            }
            if ephemeral,
               let profile,
               !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                throw ToolParamError.missingOrInvalid(
                    "profile/ephemeral",
                    expected: "either 'profile' or 'ephemeral: true', not both"
                )
            }
            let tab = try await engine.openTab(url: url, profile: profile, ephemeral: ephemeral)
            let opened = "Opened \(tab.tabId) (profile: \(tab.profile), epoch: \(tab.epoch)) -> \(tab.url)"
            return .text(tab.warning.map { "\(opened)\nWarning: \($0)" } ?? opened)

        case "browser_navigate":
            let tabId = try requireString(args, "tabId")
            let url = try requireString(args, "url")
            let tab = try await engine.navigate(tabId: tabId, url: url)
            return .text("Navigated \(tab.tabId) to \(tab.url) (epoch: \(tab.epoch))")

        case "browser_snapshot":
            let tabId = try requireString(args, "tabId")
            let selector = args["selector"]?.stringValue
            let maxElements = args["max_elements"]?.intValue.map(Int.init)
            let snap = try await engine.snapshot(tabId: tabId, selector: selector, maxElements: maxElements)
            return .text(formatCompactTree(snap))

        case "browser_click":
            let tabId = try requireString(args, "tabId")
            if args["x"] != nil || args["y"] != nil {
                let x = try requireDouble(args, "x")
                let y = try requireDouble(args, "y")
                let msg = try await engine.clickXY(tabId: tabId, x: x, y: y)
                return .text(msg)
            }
            let ref = try requireString(args, "ref")
            let epoch = try requireUInt64(args, "epoch")
            let res = try await engine.click(tabId: tabId, ref: ref, epoch: epoch)
            return .text(res.message)

        case "browser_type":
            let tabId = try requireString(args, "tabId")
            let ref = try requireString(args, "ref")
            let text = try requireString(args, "text")
            let epoch = try requireUInt64(args, "epoch")
            let submit = args["submit"]?.boolValue ?? false
            let res = try await engine.type(tabId: tabId, ref: ref, text: text, epoch: epoch, submit: submit)
            return .text(res.message)

        case "browser_eval":
            let tabId = try requireString(args, "tabId")
            let expression = try requireString(args, "expression")
            let res = try await engine.eval(tabId: tabId, expression: expression)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let jsonData = try encoder.encode(res.value)
            let jsonText = String(decoding: jsonData, as: UTF8.self)
            return .text(jsonText)

        case "browser_screenshot":
            let tabId = try requireString(args, "tabId")
            let path = args["path"]?.stringValue
            let annotate = args["annotate"]?.boolValue ?? false
            // The daemon never writes files: `vapor-browser mcp` strips `path` and saves the image
            // on its own machine. A path that reaches the daemon is reported, not written.
            let res = try await engine.screenshot(tabId: tabId, path: nil, annotate: annotate)
            var blocks: [McpContentBlock] = [
                .image(base64Data: res.base64Data, mimeType: res.mimeType),
            ]
            if let path, !path.isEmpty {
                blocks.append(.text("Not saved to \(path): the daemon does not write files. Save the image from this response, or call through `vapor-browser mcp`, which writes `path` on your machine."))
            }
            return McpCallToolResult(content: blocks)

        case "browser_press":
            let tabId = try requireString(args, "tabId")
            let key = try requireString(args, "key")
            let msg = try await engine.press(tabId: tabId, key: key)
            return .text(msg)

        case "browser_wait":
            let tabId = try requireString(args, "tabId")
            let selector = args["selector"]?.stringValue
            let text = args["text"]?.stringValue
            guard (selector != nil && !(selector?.isEmpty ?? true)) || (text != nil && !(text?.isEmpty ?? true)) else {
                throw ToolParamError.missingOrInvalid("selector/text", expected: "at least one of 'selector' or 'text'")
            }
            let timeout = args["timeout"]?.doubleValue ?? args["timeoutSecs"]?.doubleValue ?? 10.0
            let matched = try await engine.wait(tabId: tabId, selector: selector, text: text, timeoutSecs: timeout)
            if matched {
                return .text("Wait condition matched on \(tabId)")
            } else {
                return .text("Timed out waiting for condition on \(tabId)", isError: true)
            }

        case "browser_back":
            let tabId = try requireString(args, "tabId")
            let msg = try await engine.back(tabId: tabId)
            return .text(msg)

        case "browser_reload":
            let tabId = try requireString(args, "tabId")
            let msg = try await engine.reload(tabId: tabId)
            return .text(msg)

        case "browser_logs":
            let tabId = try requireString(args, "tabId")
            let clear = args["clear"]?.boolValue ?? false
            let entries = try await engine.logs(tabId: tabId, clear: clear)
            if entries.isEmpty {
                return .text("No diagnostic logs.")
            }
            let lines = entries.map { entry -> String in
                var parts = ["[\(entry.kind.rawValue)]", entry.message]
                if let status = entry.status {
                    parts.append("(status \(status))")
                }
                if let url = entry.url, !url.isEmpty {
                    parts.append("— \(url)")
                }
                return parts.joined(separator: " ")
            }
            return .text(lines.joined(separator: "\n"))

        case "browser_close":
            let tabId = try requireString(args, "tabId")
            let tab = try await engine.closeTab(tabId: tabId)
            return .text("Closed \(tab.tabId) (profile: \(tab.profile))")

        case "browser_show_window", "browser_show":
            let tabId = args["tabId"]?.stringValue
            let visible = args["visible"]?.boolValue ?? true
            let message = args["message"]?.stringValue
            let wait = args["wait"]?.boolValue ?? false
            if visible && wait {
                let handoff = try await engine.showWindowAndWait(tabId: tabId, message: message)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let jsonData = try encoder.encode(handoff)
                return .text(String(decoding: jsonData, as: UTF8.self))
            }
            let msg = try await engine.showWindow(tabId: tabId, visible: visible, message: message)
            return .text(msg)

        default:
            throw ToolParamError.unknownTool(name)
        }
    }

    private func requireString(_ args: [String: JSONValue], _ key: String) throws -> String {
        guard let val = args[key]?.stringValue, !val.isEmpty else {
            throw ToolParamError.missingOrInvalid(key, expected: "non-empty string")
        }
        return val
    }

    private func requireUInt64(_ args: [String: JSONValue], _ key: String) throws -> UInt64 {
        guard let val = args[key]?.uint64Value else {
            throw ToolParamError.missingOrInvalid(key, expected: "non-negative integer")
        }
        return val
    }

    private func requireDouble(_ args: [String: JSONValue], _ key: String) throws -> Double {
        guard let val = args[key]?.doubleValue, val.isFinite else {
            throw ToolParamError.missingOrInvalid(key, expected: "finite number")
        }
        return val
    }
}

private enum ToolParamError: Error, LocalizedError {
    case missingOrInvalid(String, expected: String)
    case unknownTool(String)

    var errorDescription: String? {
        switch self {
        case .missingOrInvalid(let key, let expected):
            return "Missing or invalid argument '\(key)' (expected \(expected))"
        case .unknownTool(let name):
            return "Unknown tool '\(name)'"
        }
    }
}
