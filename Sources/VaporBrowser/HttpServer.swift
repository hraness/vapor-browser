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
            head += "Access-Control-Allow-Headers: Content-Type, Accept, Authorization, Mcp-Session-Id\r\n"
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
                    logStderr("WARNING: listening on \(self.host) without --auth-token. Anything that can reach this port can drive every signed-in profile.")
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

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                logStderr("HTTP receive error: \(error.localizedDescription)")
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            switch Self.tryParseRequest(from: accumulated) {
            case .complete(let request):
                Task {
                    let response = await self.admit(request)
                    self.sendResponse(response, on: connection)
                }
            case .incomplete:
                if isComplete {
                    if !accumulated.isEmpty {
                        let response = HTTPResponse.error(status: 400, reason: "Bad Request", message: "Incomplete HTTP request")
                        self.sendResponse(response, on: connection)
                    } else {
                        connection.cancel()
                    }
                } else {
                    self.receiveHTTPRequest(on: connection, buffer: accumulated)
                }
            case .invalid(let reason):
                let response = HTTPResponse.error(status: 400, reason: "Bad Request", message: reason)
                self.sendResponse(response, on: connection)
            }
        }
    }

    private func sendResponse(_ response: HTTPResponse, on connection: NWConnection) {
        let payload = response.serialize()
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Admission

    /// Applies `RequestAdmission` before any route runs, so a web page or a rebound hostname never
    /// reaches the dispatcher.
    private func admit(_ request: HTTPRequest) async -> HTTPResponse {
        switch admission.evaluate(method: request.method, path: request.path, headers: request.headers) {
        case .deny(let status, let reason, let message):
            return .error(status: status, reason: reason, message: message)
        case .allow:
            var response = await route(request)
            response.corsOrigin = admission.corsOrigin(for: request.headers)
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

    // MARK: - HTTP/1.1 Parser

    private enum ParseResult {
        case incomplete
        case complete(HTTPRequest)
        case invalid(String)
    }

    private static let headerDelimiter = Data("\r\n\r\n".utf8)
    private static let maxRequestBytes = 32 * 1024 * 1024

    private static func tryParseRequest(from data: Data) -> ParseResult {
        if data.count > maxRequestBytes {
            return .invalid("Request exceeds maximum size")
        }
        guard let headerRange = data.range(of: headerDelimiter) else {
            return .incomplete
        }

        let headerData = data.subdata(in: 0..<headerRange.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .invalid("Invalid UTF-8 in HTTP headers")
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .invalid("Empty HTTP request line")
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2 else {
            return .invalid("Malformed HTTP request line")
        }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let bodyStart = headerRange.upperBound
        let rawBody = data.subdata(in: bodyStart..<data.count)

        if let transferEncoding = headers["transfer-encoding"],
           transferEncoding.lowercased().contains("chunked")
        {
            switch decodeChunkedBody(rawBody) {
            case .incomplete:
                return .incomplete
            case .invalid(let msg):
                return .invalid(msg)
            case .complete(let decoded):
                return .complete(HTTPRequest(method: method, path: path, headers: headers, body: decoded))
            }
        }

        if let lengthStr = headers["content-length"] {
            guard let expectedLength = Int(lengthStr), expectedLength >= 0 else {
                return .invalid("Invalid Content-Length header")
            }
            if rawBody.count < expectedLength {
                return .incomplete
            }
            let body = rawBody.prefix(expectedLength)
            return .complete(HTTPRequest(method: method, path: path, headers: headers, body: Data(body)))
        }

        return .complete(HTTPRequest(method: method, path: path, headers: headers, body: rawBody))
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
