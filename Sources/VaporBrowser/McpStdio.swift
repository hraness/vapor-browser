import AppKit
import Foundation
import VaporBrowserCore

/// Newline-delimited JSON-RPC 2.0 stdio bridge for MCP clients
/// (Claude Code, Codex, Antigravity, OpenCode, Cursor, Windsurf, Zed, Goose).
///
/// Strictly keeps all diagnostic output on `stderr` and writes only valid JSON-RPC 2.0
/// responses to `stdout`.
enum McpStdio {
    /// Runs the stdio MCP bridge forwarding requests to a running `vapor-browser serve` daemon
    /// via `POST <daemonURL>/mcp`.
    static func runDaemonProxy(daemonURL: String) async {
        let baseURL = daemonURL.hasSuffix("/") ? String(daemonURL.dropLast()) : daemonURL
        let daemonBase = baseURL.hasSuffix("/mcp") ? String(baseURL.dropLast(4)) : baseURL
        let mcpEndpoint = baseURL.hasSuffix("/mcp") ? baseURL : "\(baseURL)/mcp"
        guard let url = URL(string: mcpEndpoint) else {
            logStderr("Invalid daemon URL: '\(daemonURL)'")
            return
        }

        await Task.detached {
            ensureLocalDaemonRunning(daemonURL: daemonBase)
        }.value

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3600
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config)

        logStderr("MCP stdio bridge started (forwarding to \(mcpEndpoint))")

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }

            let requestData = Data(trimmed.utf8)
            // A screenshot `path` is written here, on the agent's machine, never by the daemon.
            let localScreenshot = McpClientScreenshot.extractPath(from: requestData)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let token = daemonAuthToken() {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = localScreenshot?.forwarded ?? requestData

            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse {
                    if http.statusCode == 202 || data.isEmpty {
                        // Notification accepted — no response required on stdout.
                        continue
                    }
                    if http.statusCode >= 400 {
                        let bodyStr = String(decoding: data, as: UTF8.self)
                        writeErrorResponse(
                            requestData: requestData,
                            message: "Daemon returned HTTP \(http.statusCode): \(bodyStr)"
                        )
                        continue
                    }
                }
                if let localScreenshot {
                    writeStdoutLine(McpClientScreenshot.saveImage(response: data, to: localScreenshot.path, write: writeLocalFile))
                } else {
                    writeStdoutLine(data)
                }
            } catch {
                logStderr("Failed to forward MCP request to \(mcpEndpoint): \(error.localizedDescription)")
                writeErrorResponse(
                    requestData: requestData,
                    message: "Cannot reach vapor-browser daemon at \(baseURL) (\(error.localizedDescription)). Start it with `vapor-browser serve` or run `vapor-browser mcp --standalone`."
                )
            }
        }

        logStderr("MCP stdio bridge reached EOF; exiting.")
    }

    /// Runs an in-process `WebKitEngine` + `McpDispatcher` over stdio without a separate daemon.
    @MainActor
    static func runStandalone() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let engine = WebKitEngine()
        let dispatcher = McpDispatcher(engine: engine)

        logStderr("MCP stdio standalone server started (in-process WebKitEngine)")

        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine(strippingNewline: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    continue
                }
                let original = Data(trimmed.utf8)
                let localScreenshot = McpClientScreenshot.extractPath(from: original)
                let payload = localScreenshot?.forwarded ?? original
                let semaphore = DispatchSemaphore(value: 0)
                let box = ResponseBox()

                Task {
                    box.data = await dispatcher.handleJSON(payload)
                    semaphore.signal()
                }
                semaphore.wait()

                if let reply = box.data, !reply.isEmpty {
                    if let localScreenshot {
                        writeStdoutLine(McpClientScreenshot.saveImage(response: reply, to: localScreenshot.path, write: writeLocalFile))
                    } else {
                        writeStdoutLine(reply)
                    }
                }
            }

            logStderr("MCP stdio standalone server reached EOF; exiting.")
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }

        app.run()
    }

    private static func writeLocalFile(_ data: Data, _ path: String) throws {
        let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func writeStdoutLine(_ data: Data) {
        var output = data
        if output.last != UInt8(ascii: "\n") {
            output.append(UInt8(ascii: "\n"))
        }
        FileHandle.standardOutput.write(output)
    }

    private static func writeErrorResponse(requestData: Data, message: String) {
        let parsedId = (try? JSONDecoder().decode(McpRequest.self, from: requestData))?.id
        // Per JSON-RPC 2.0, notifications (id == nil) do not receive error responses.
        if parsedId == nil,
           let parsed = try? JSONDecoder().decode(McpRequest.self, from: requestData),
           parsed.id == nil
        {
            return
        }
        let errResp = McpResponse.failure(
            id: parsedId,
            error: McpError(code: McpError.internalError, message: message)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let encoded = try? encoder.encode(errResp) {
            writeStdoutLine(encoded)
        }
    }
}

private final class ResponseBox: @unchecked Sendable {
    var data: Data?
}
