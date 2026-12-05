import Foundation
import Network
import VaporBrowserCore

/// Parsed minimal HTTP/1.1 request.
struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

/// Minimal HTTP/1.1 response.
struct HTTPResponse: Sendable {
    let statusCode: Int
    let reasonPhrase: String
    let contentType: String
    let body: Data
    /// Set only for an origin the operator allowed with `--allow-origin`.
    var corsOrigin: String?
    /// Challenge sent with a 401.
    var wwwAuthenticate: String?

    static func json(_ data: Data, status: Int = 200, reason: String = "OK") -> HTTPResponse {
        HTTPResponse(statusCode: status, reasonPhrase: reason, contentType: "application/json; charset=utf-8", body: data)
    }

    static func accepted() -> HTTPResponse {
        HTTPResponse(statusCode: 202, reasonPhrase: "Accepted", contentType: "application/json; charset=utf-8", body: Data())
    }

    static func noContent() -> HTTPResponse {
        HTTPResponse(statusCode: 204, reasonPhrase: "No Content", contentType: "text/plain; charset=utf-8", body: Data())
    }

    static func error(status: Int, reason: String, message: String) -> HTTPResponse {
        let payload: [String: String] = ["error": message]
        let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"error\":\"Internal error\"}".utf8)
        return HTTPResponse(statusCode: status, reasonPhrase: reason, contentType: "application/json; charset=utf-8", body: data)
    }

    func serialize() -> Data {
        var head = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        if let corsOrigin {
            head += "Access-Control-Allow-Origin: \(corsOrigin)\r\n"
            head += "Vary: Origin\r\n"
            head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
            head += "Access-Control-Allow-Headers: Content-Type, Accept, Authorization, Mcp-Session-Id, Mcp-Protocol-Version, Last-Event-ID\r\n"
        }
        if let wwwAuthenticate {
            head += "WWW-Authenticate: \(wwwAuthenticate)\r\n"
        }
        head += "Connection: close\r\n"
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

/// Zero-dependency `Network.framework` HTTP/1.1 server hosting:
/// - `GET /health`
/// - `GET /profiles`
/// - `POST /mcp` (Streamable HTTP JSON-RPC 2.0 MCP endpoint)
/// - `POST /rpc` (Typed `DaemonCommand` -> `DaemonResult` endpoint for CLI & stdio bridge)
final class VaporHttpServer: @unchecked Sendable {
    static let defaultHost = "127.0.0.1"
    static let defaultPort: UInt16 = 7846
    static let version = VaporBrowserVersion.current

    let host: String
    let port: UInt16
    private let dispatcher: McpDispatcher
    private let profilesProvider: (@Sendable () async -> JSONValue)?
    private let admission: RequestAdmission
    private let queue = DispatchQueue(label: "vapor-browser.http-server", qos: .userInitiated)
    private var listener: NWListener?

    init(
        host: String = VaporHttpServer.defaultHost,
        port: UInt16 = VaporHttpServer.defaultPort,
        dispatcher: McpDispatcher,
        profilesProvider: (@Sendable () async -> JSONValue)? = nil,
        admission: RequestAdmission? = nil
    ) {
        self.host = host
        self.port = port
        self.dispatcher = dispatcher
        self.profilesProvider = profilesProvider
        self.admission = admission ?? RequestAdmission(listenHost: host)
    }

    func start() throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(
                domain: "VaporHttpServer",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid port: \(port)"]
            )
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: nwPort
        )

        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                logStderr("vapor-browser daemon listening on http://\(self.host):\(self.port)")
                logStderr("  GET  /health   — liveness check")
                logStderr("  POST /mcp      — Streamable HTTP MCP (JSON-RPC 2.0)")
                logStderr("  POST /rpc      — CLI & stdio bridge RPC")
                if !self.admission.isLoopbackOnly, self.admission.authToken == nil {
                    logStderr("WARNING: listening on \(self.host) with no token (--allow-unauthenticated). Anything that can reach this port can drive every signed-in profile.")
                }
            case .failed(let error):
                logStderr("HTTP listener failed on http://\(self.host):\(self.port): \(error.localizedDescription)")
                Foundation.exit(1)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: - Connection Handling

    /// Per-connection receive state. Only touched on `queue`.
    private final class ConnectionState: @unchecked Sendable {
        var buffer = Data()
        var head: HTTPRequestHead?
        /// Set once a response has been chosen, so the read deadline and late data are ignored.
        var finished = false
        /// The read deadline. Cancelled as soon as the request is answered or handed to a route.
        var deadline: DispatchWorkItem?

        func settle() {
            finished = true
            buffer = Data()
            deadline?.cancel()
            deadline = nil
        }
    }

    /// How long a client has to deliver a complete request. Responses may take far longer (a
    /// handoff waits for a person); this bounds only the time we hold a half-sent request.
    private static let requestReadTimeout: TimeInterval = 30

    /// How long a refused upload is read and thrown away before the connection is closed. Closing
    /// while the client is still sending resets the connection, and the client never sees the 401
    /// or 403 that explains why.
    private static let refusalDrainTimeout: TimeInterval = 1

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let state = ConnectionState()
        // Weak captures: an answered request must not be kept alive until its deadline passes.
        let deadline = DispatchWorkItem { [weak self, weak state, weak connection] in
            guard let self, let state, let connection, !state.finished else { return }
            self.finish(
                state,
                with: .error(status: 408, reason: "Request Timeout", message: "Request was not completed in time"),
                on: connection
            )
        }
        state.deadline = deadline
        queue.asyncAfter(deadline: .now() + Self.requestReadTimeout, execute: deadline)
        receiveHTTPRequest(on: connection, state: state)
    }

    private func receiveHTTPRequest(on connection: NWConnection, state: ConnectionState) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, !state.finished else {
                connection.cancel()
                return
            }
            if let error {
                logStderr("HTTP receive error: \(error.localizedDescription)")
                state.settle()
                connection.cancel()
                return
            }
            if let data, !data.isEmpty {
                state.buffer.append(data)
            }

            // 1. Decide from the head alone. A refused request is answered before its body is read.
            if state.head == nil {
                switch HTTPRequestHead.parse(state.buffer) {
                case .incomplete:
                    self.continueOrFail(connection: connection, state: state, isComplete: isComplete)
                    return
                case .invalid(let status, let reason, let message):
                    self.finish(state, with: .error(status: status, reason: reason, message: message), on: connection)
                    return
                case .head(let head):
                    if let refusal = self.refusal(for: head) {
                        let unreadBody = !isComplete && Self.expectsMoreBody(after: state.buffer, head: head)
                        state.settle()
                        if unreadBody {
                            self.sendThenDrain(refusal, on: connection)
                        } else {
                            self.sendResponse(refusal, on: connection)
                        }
                        return
                    }
                    state.head = head
                    if head.headers["expect"]?.lowercased() == "100-continue" {
                        connection.send(
                            content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in }
                        )
                    }
                }
            }
            guard let head = state.head else { return }

            // 2. Collect the body of an admitted request.
            switch Self.parseBody(from: state.buffer, head: head) {
            case .incomplete:
                self.continueOrFail(connection: connection, state: state, isComplete: isComplete)
            case .invalid(let reason):
                self.finish(state, with: .error(status: 400, reason: "Bad Request", message: reason), on: connection)
            case .complete(let body):
                state.settle()
                let request = HTTPRequest(method: head.method, path: head.path, headers: head.headers, body: body)
                Task {
                    var response = await self.route(request)
                    response.corsOrigin = self.admission.corsOrigin(for: request.headers)
                    self.sendResponse(response, on: connection)
                }
            }
        }
    }

    private func continueOrFail(connection: NWConnection, state: ConnectionState, isComplete: Bool) {
        if !isComplete {
            receiveHTTPRequest(on: connection, state: state)
        } else if state.buffer.isEmpty {
            state.settle()
            connection.cancel()
        } else {
            finish(state, with: .error(status: 400, reason: "Bad Request", message: "Incomplete HTTP request"), on: connection)
        }
    }

    private func finish(_ state: ConnectionState, with response: HTTPResponse, on connection: NWConnection) {
        state.settle()
        sendResponse(response, on: connection)
    }

    /// Whether the client has announced body bytes that have not arrived yet.
    private static func expectsMoreBody(after buffer: Data, head: HTTPRequestHead) -> Bool {
        if head.headers["transfer-encoding"] != nil {
            return true
        }
        guard let declared = head.headers["content-length"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) else {
            return false
        }
        return declared > buffer.count - head.bodyOffset
    }

    /// Bounds how long a refused upload is drained. Only touched on `queue`.
    private final class DrainState: @unchecked Sendable {
        var timer: DispatchWorkItem?
        var closed = false

        func close(_ connection: NWConnection) {
            guard !closed else { return }
            closed = true
            timer?.cancel()
            timer = nil
            connection.cancel()
        }
    }

    /// Sends a refusal, then reads and discards what the client is still uploading for a moment
    /// before closing. Nothing is buffered.
    private func sendThenDrain(_ response: HTTPResponse, on connection: NWConnection) {
        let drain = DrainState()
        let timer = DispatchWorkItem { [weak connection] in
            guard let connection else { return }
            drain.close(connection)
        }
        drain.timer = timer
        queue.asyncAfter(deadline: .now() + Self.refusalDrainTimeout, execute: timer)
        connection.send(content: response.serialize(), completion: .contentProcessed { _ in })
        discard(on: connection, drain: drain)
    }

    private func discard(on connection: NWConnection, drain: DrainState) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, isComplete, error in
            guard let self, error == nil, !isComplete, !drain.closed else {
                drain.close(connection)
                return
            }
            self.discard(on: connection, drain: drain)
        }
    }

    private func sendResponse(_ response: HTTPResponse, on connection: NWConnection) {
        let payload = response.serialize()
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Admission

    /// Applies `RequestAdmission` to the request head. No route runs, and no body is read, for a
    /// web page, a rebound hostname or a caller without the token.
    private func refusal(for head: HTTPRequestHead) -> HTTPResponse? {
        switch admission.evaluate(method: head.method, path: head.path, headers: head.headers) {
        case .allow:
            return nil
        case .deny(let status, let reason, let message):
            var response = HTTPResponse.error(status: status, reason: reason, message: message)
            if status == 401 {
                response.wwwAuthenticate = "Bearer"
            }
            return response
        }
    }

    // MARK: - Routing

    private func route(_ request: HTTPRequest) async -> HTTPResponse {
        let cleanPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path

        if request.method == "OPTIONS" {
            return .noContent()
        }

        switch (request.method, cleanPath) {
        case ("GET", "/health"):
            let body = Data("{\"status\":\"ok\",\"version\":\"\(Self.version)\"}".utf8)
            return .json(body)

        case ("GET", "/profiles"):
            if let profilesProvider {
                let summary = await profilesProvider()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let data = try? encoder.encode(DaemonResult.success(summary)) {
                    return .json(data)
                }
            }
            let fallback = await dispatcher.dispatchDaemonCommand(.listTabs(profile: nil))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = (try? encoder.encode(fallback)) ?? Data("{\"ok\":false,\"error\":\"Encoding failed\"}".utf8)
            return .json(data)

        case ("POST", "/mcp"):
            guard let responseData = await dispatcher.handleJSON(request.body) else {
                return .accepted()
            }
            return .json(responseData)

        case ("POST", "/rpc"):
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let command: DaemonCommand
            do {
                command = try JSONDecoder().decode(DaemonCommand.self, from: request.body)
            } catch {
                let failure = DaemonResult.failure("Invalid DaemonCommand JSON: \(error.localizedDescription)")
                let data = (try? encoder.encode(failure)) ?? Data("{\"ok\":false,\"error\":\"Invalid JSON\"}".utf8)
                return .json(data, status: 400, reason: "Bad Request")
            }
            let result = await dispatcher.dispatchDaemonCommand(command)
            let data = (try? encoder.encode(result)) ?? Data("{\"ok\":false,\"error\":\"Encoding failed\"}".utf8)
            return .json(data)

        default:
            return .error(status: 404, reason: "Not Found", message: "Unknown route \(request.method) \(cleanPath)")
        }
    }

    // MARK: - HTTP/1.1 Body

    private enum BodyResult {
        case incomplete
        case complete(Data)
        case invalid(String)
    }

    private static let maxRequestBytes = 32 * 1024 * 1024

    private static func parseBody(from data: Data, head: HTTPRequestHead) -> BodyResult {
        if data.count > maxRequestBytes {
            return .invalid("Request exceeds maximum size")
        }
        let rawBody = data.subdata(in: data.index(data.startIndex, offsetBy: head.bodyOffset)..<data.endIndex)

        if let transferEncoding = head.headers["transfer-encoding"],
           transferEncoding.lowercased().contains("chunked")
        {
            switch decodeChunkedBody(rawBody) {
            case .incomplete:
                return .incomplete
            case .invalid(let msg):
                return .invalid(msg)
            case .complete(let decoded):
                return .complete(decoded)
            }
        }

        if let lengthStr = head.headers["content-length"] {
            guard let expectedLength = Int(lengthStr), expectedLength >= 0 else {
                return .invalid("Invalid Content-Length header")
            }
            guard expectedLength <= maxRequestBytes else {
                return .invalid("Request exceeds maximum size")
            }
            if rawBody.count < expectedLength {
                return .incomplete
            }
            return .complete(Data(rawBody.prefix(expectedLength)))
        }

        return .complete(rawBody)
    }

    private enum ChunkedParseResult {
        case incomplete
        case complete(Data)
        case invalid(String)
    }

    private static func decodeChunkedBody(_ data: Data) -> ChunkedParseResult {
        var result = Data()
        var offset = data.startIndex
        let crlf = Data("\r\n".utf8)

        while true {
            guard let lineEnd = data.range(of: crlf, in: offset..<data.endIndex) else {
                return .incomplete
            }
            let sizeData = data.subdata(in: offset..<lineEnd.lowerBound)
            guard let sizeLine = String(data: sizeData, encoding: .utf8) else {
                return .invalid("Invalid chunk size encoding")
            }
            let sizeHex = sizeLine.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let chunkSize = Int(sizeHex, radix: 16), chunkSize >= 0 else {
                return .invalid("Malformed chunk size '\(sizeHex)'")
            }

            let chunkStart = lineEnd.upperBound
            if chunkSize == 0 {
                // Terminal chunk followed by trailing CRLF (or trailers + CRLF).
                if data.endIndex - chunkStart < 2 {
                    return .incomplete
                }
                return .complete(result)
            }

            guard let chunkEnd = data.index(chunkStart, offsetBy: chunkSize, limitedBy: data.endIndex),
                  let nextOffset = data.index(chunkEnd, offsetBy: 2, limitedBy: data.endIndex)
            else {
                return .incomplete
            }
            result.append(data[chunkStart..<chunkEnd])
            offset = nextOffset
        }
    }
}

/// Parses `host:port` or `http://host:port` into `(host, port)`.
func parseListenAddress(_ raw: String) -> (host: String, port: UInt16)? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        return nil
    }
    if trimmed.contains("://"), let url = URL(string: trimmed) {
        let host = url.host ?? VaporHttpServer.defaultHost
        let port = url.port.flatMap { UInt16(exactly: $0) } ?? VaporHttpServer.defaultPort
        return (host, port)
    }
    if let colon = trimmed.lastIndex(of: ":") {
        let hostPart = String(trimmed[..<colon])
        let portPart = String(trimmed[trimmed.index(after: colon)...])
        guard let port = UInt16(portPart) else { return nil }
        let host = hostPart.isEmpty ? VaporHttpServer.defaultHost : hostPart
        return (host, port)
    }
    if let port = UInt16(trimmed) {
        return (VaporHttpServer.defaultHost, port)
    }
    return nil
}

/// Writes a diagnostic line strictly to `stderr` so `stdout` stays clean for JSON/MCP.
func logStderr(_ message: String) {
    let line = "[vapor-browser] \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
}
