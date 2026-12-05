import Foundation

/// The request line and headers of an HTTP/1.1 request, parsed strictly enough that the
/// admission decision cannot be confused: one `Host`, one `Origin`, one `Authorization`, no bare
/// line breaks, and a bounded size. The body is not needed to decide, so the daemon parses the
/// head as soon as it arrives and refuses a request before reading megabytes of it.
public struct HTTPRequestHead: Sendable, Equatable {
    public let method: String
    public let path: String
    /// Header names lowercased.
    public let headers: [String: String]
    /// Offset of the first body byte in the buffer the head was parsed from.
    public let bodyOffset: Int

    public enum ParseResult: Sendable, Equatable {
        case incomplete
        case invalid(status: Int, reason: String, message: String)
        case head(HTTPRequestHead)
    }

    public static let maxHeaderBytes = 64 * 1024

    /// Headers whose value drives admission or framing. A second copy is how one parser is made
    /// to disagree with another, so a duplicate is refused instead of resolved.
    static let singletonHeaders: Set<String> = [
        "host", "origin", "authorization", "content-length", "transfer-encoding", "sec-fetch-site",
    ]

    private static let delimiter = Data("\r\n\r\n".utf8)

    public static func parse(_ data: Data) -> ParseResult {
        guard let range = data.range(of: delimiter) else {
            if data.count > maxHeaderBytes {
                return .invalid(status: 431, reason: "Request Header Fields Too Large", message: "Request headers exceed \(maxHeaderBytes) bytes")
            }
            return .incomplete
        }
        let headLength = data.distance(from: data.startIndex, to: range.lowerBound)
        guard headLength <= maxHeaderBytes else {
            return .invalid(status: 431, reason: "Request Header Fields Too Large", message: "Request headers exceed \(maxHeaderBytes) bytes")
        }
        guard let text = String(data: data.subdata(in: data.startIndex..<range.lowerBound), encoding: .utf8) else {
            return bad("Invalid UTF-8 in HTTP headers")
        }

        let lines = text.components(separatedBy: "\r\n")
        guard !lines.contains(where: { $0.contains("\r") || $0.contains("\n") }) else {
            return bad("Bare line break in HTTP headers")
        }
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return bad("Empty HTTP request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[1].hasPrefix("/"), parts[2].hasPrefix("HTTP/1.") else {
            return bad("Malformed HTTP request line")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                return bad("Malformed HTTP header line")
            }
            let name = line[..<colon]
            guard !name.isEmpty, !name.contains(where: { $0 == " " || $0 == "\t" }) else {
                return bad("Malformed HTTP header name")
            }
            let key = name.lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[key] != nil, singletonHeaders.contains(key) {
                return bad("Duplicate \(key) header")
            }
            headers[key] = value
        }

        return .head(
            HTTPRequestHead(
                method: String(parts[0]).uppercased(),
                path: String(parts[1]),
                headers: headers,
                bodyOffset: data.distance(from: data.startIndex, to: range.upperBound)
            )
        )
    }

    private static func bad(_ message: String) -> ParseResult {
        .invalid(status: 400, reason: "Bad Request", message: message)
    }
}
