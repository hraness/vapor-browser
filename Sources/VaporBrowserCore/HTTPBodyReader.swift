import Foundation

/// Reads an HTTP/1.1 request body incrementally: each received packet is processed once, so a
/// large or finely chunked upload costs time in proportion to its size.
public struct HTTPBodyReader: Sendable {
    public enum Framing: Equatable, Sendable {
        /// Neither `Content-Length` nor `Transfer-Encoding`: the request has no body.
        case none
        case length(Int)
        case chunked
    }

    public enum Progress: Equatable, Sendable {
        case needMore
        case complete(Data)
        case invalid(status: Int, reason: String, message: String)
    }

    public static let defaultMaxBodyBytes = 32 * 1024 * 1024
    static let maxLineBytes = 4 * 1024
    static let maxTrailerBytes = 64 * 1024

    /// Chooses the framing from the request headers (names lowercased), or refuses the request.
    /// Only `Transfer-Encoding: chunked` is understood, and never together with `Content-Length`.
    public static func framing(
        headers: [String: String],
        maxBodyBytes: Int = defaultMaxBodyBytes
    ) -> Result<Framing, BodyError> {
        let transferEncoding = headers["transfer-encoding"]
        let contentLength = headers["content-length"]
        if let transferEncoding {
            guard transferEncoding.trimmingCharacters(in: .whitespaces).lowercased() == "chunked" else {
                return .failure(BodyError(status: 501, reason: "Not Implemented", message: "Unsupported Transfer-Encoding '\(transferEncoding)'; only 'chunked' is accepted"))
            }
            guard contentLength == nil else {
                return .failure(BodyError(status: 400, reason: "Bad Request", message: "Content-Length and Transfer-Encoding cannot both be set"))
            }
            return .success(.chunked)
        }
        if let contentLength {
            let trimmed = contentLength.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.count <= 12, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let length = Int(trimmed)
            else {
                return .failure(BodyError(status: 400, reason: "Bad Request", message: "Invalid Content-Length header"))
            }
            guard length <= maxBodyBytes else {
                return .failure(BodyError(status: 413, reason: "Content Too Large", message: "Request exceeds maximum size"))
            }
            return .success(.length(length))
        }
        return .success(.none)
    }

    public struct BodyError: Error, Equatable, Sendable {
        public let status: Int
        public let reason: String
        public let message: String
    }

    private enum State: Equatable {
        case sizeLine
        case data(remaining: Int)
        case dataEnd
        case trailers
        case done
        case failed
    }

    private let framing: Framing
    private let maxBodyBytes: Int
    private var body = Data()
    private var state: State
    private var line: [UInt8] = []
    private var trailerBytes = 0

    public init(framing: Framing, maxBodyBytes: Int = defaultMaxBodyBytes) {
        self.framing = framing
        self.maxBodyBytes = maxBodyBytes
        self.state = .sizeLine
        if case .length(let length) = framing {
            body.reserveCapacity(length)
        }
    }

    /// Feeds newly received bytes. Bytes after a complete body are ignored (no pipelining).
    public mutating func consume(_ data: Data) -> Progress {
        switch framing {
        case .none:
            return .complete(Data())
        case .length(let length):
            let needed = length - body.count
            if needed > 0 {
                body.append(data.prefix(needed))
            }
            return body.count >= length ? .complete(body) : .needMore
        case .chunked:
            return consumeChunked(data)
        }
    }

    private mutating func consumeChunked(_ data: Data) -> Progress {
        if state == .done { return .complete(body) }
        if state == .failed { return Self.bad("Malformed chunked body") }

        var index = data.startIndex
        while index < data.endIndex {
            switch state {
            case .sizeLine, .dataEnd, .trailers:
                let byte = data[index]
                index = data.index(after: index)
                line.append(byte)
                if state == .trailers {
                    trailerBytes += 1
                    if trailerBytes > Self.maxTrailerBytes { return fail("Chunked trailers are too large") }
                } else if line.count > Self.maxLineBytes {
                    return fail("Chunk size line is too long")
                }
                guard line.count >= 2, line[line.count - 2] == 0x0D, line[line.count - 1] == 0x0A else {
                    if state == .dataEnd, line.count >= 2 { return fail("Missing CRLF after chunk data") }
                    continue
                }
                let content = Array(line.dropLast(2))
                line.removeAll(keepingCapacity: true)
                if let problem = handleLine(content) { return problem }
                if state == .done { return .complete(body) }
            case .data(let remaining):
                let available = data.distance(from: index, to: data.endIndex)
                let take = min(available, remaining)
                let end = data.index(index, offsetBy: take)
                body.append(data[index..<end])
                index = end
                state = remaining - take == 0 ? .dataEnd : .data(remaining: remaining - take)
            case .done:
                return .complete(body)
            case .failed:
                return Self.bad("Malformed chunked body")
            }
        }
        return .needMore
    }

    private mutating func handleLine(_ content: [UInt8]) -> Progress? {
        switch state {
        case .sizeLine:
            guard let text = String(bytes: content, encoding: .ascii) else {
                return fail("Invalid chunk size encoding")
            }
            let sizeField = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")) } ?? ""
            guard !sizeField.isEmpty, sizeField.count <= 16, sizeField.allSatisfy(\.isHexDigit),
                  let size = Int(sizeField, radix: 16)
            else {
                return fail("Malformed chunk size '\(sizeField)'")
            }
            if size == 0 {
                state = .trailers
                return nil
            }
            guard size <= maxBodyBytes - body.count else {
                state = .failed
                return .invalid(status: 413, reason: "Content Too Large", message: "Request exceeds maximum size")
            }
            state = .data(remaining: size)
            return nil
        case .dataEnd:
            // `line` held exactly CRLF: the chunk's data was followed by its terminator.
            guard content.isEmpty else { return fail("Missing CRLF after chunk data") }
            state = .sizeLine
            return nil
        case .trailers:
            if content.isEmpty {
                state = .done
            }
            return nil
        case .data, .done, .failed:
            return nil
        }
    }

    private mutating func fail(_ message: String) -> Progress {
        state = .failed
        return Self.bad(message)
    }

    private static func bad(_ message: String) -> Progress {
        .invalid(status: 400, reason: "Bad Request", message: message)
    }
}
