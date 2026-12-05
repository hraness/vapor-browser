import Foundation

/// Decides whether an HTTP request may reach the daemon's routes.
///
/// The daemon drives signed-in browser profiles, so a request is a capability. Two callers must
/// never hold it: a web page open in the person's everyday browser (which can reach
/// `127.0.0.1` with `fetch`), and a hostile domain that resolves to the daemon's address (DNS
/// rebinding). CLI, stdio-proxy and MCP clients are ordinary HTTP clients: they send no `Origin`
/// and address the daemon by the host it listens on.
public struct RequestAdmission: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        case allow
        case deny(status: Int, reason: String, message: String)
    }

    /// Host the listener is bound to (`127.0.0.1` by default).
    public let listenHost: String
    /// Extra `Host` names accepted besides loopback and `listenHost` (for example a MagicDNS name).
    public let allowedHosts: Set<String>
    /// Browser origins allowed to call the daemon. Empty by default: no web page may.
    public let allowedOrigins: Set<String>
    /// When set, every route except `GET /health` needs `Authorization: Bearer <token>`.
    public let authToken: String?

    public init(
        listenHost: String,
        allowedHosts: Set<String> = [],
        allowedOrigins: Set<String> = [],
        authToken: String? = nil
    ) {
        self.listenHost = Self.normalizeHost(listenHost)
        self.allowedHosts = Set(allowedHosts.map(Self.normalizeHost))
        self.allowedOrigins = Set(allowedOrigins.map(Self.normalizeOrigin))
        let trimmed = authToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authToken = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// True when the listener is reachable only from this machine.
    public var isLoopbackOnly: Bool {
        Self.loopbackHosts.contains(listenHost)
    }

    /// - Parameter headers: header names lowercased, as the daemon's parser stores them.
    public func evaluate(method: String, path: String, headers: [String: String]) -> Decision {
        // 1. A `Host` we do not answer to means the name was pointed at us by someone else.
        if let rawHost = headers["host"], !rawHost.isEmpty {
            let host = Self.normalizeHost(rawHost)
            guard Self.loopbackHosts.contains(host) || host == listenHost || allowedHosts.contains(host) else {
                return .deny(
                    status: 403,
                    reason: "Forbidden",
                    message: "Host '\(rawHost)' is not served by this daemon. Start it with --allow-host to accept it."
                )
            }
        }

        // 2. Browsers attach `Origin` to every cross-origin request that can have an effect.
        if let rawOrigin = headers["origin"] {
            guard allowedOrigins.contains(Self.normalizeOrigin(rawOrigin)) else {
                return .deny(
                    status: 403,
                    reason: "Forbidden",
                    message: "Requests from web pages are not accepted. Start the daemon with --allow-origin to permit one."
                )
            }
        } else if let site = headers["sec-fetch-site"]?.lowercased(), site == "cross-site" || site == "same-site" {
            // A browser subresource request (image, script, form GET) that carries no `Origin`.
            return .deny(
                status: 403,
                reason: "Forbidden",
                message: "Requests from web pages are not accepted."
            )
        }

        // 3. Preflights are only ever sent by browsers; an allowed origin gets its answer in `route`.
        if method == "OPTIONS", headers["origin"] == nil {
            return .deny(status: 403, reason: "Forbidden", message: "Preflight requests are not accepted.")
        }

        // 4. Optional shared secret, for listeners other machines can reach.
        if let authToken, !(method == "GET" && Self.pathOnly(path) == "/health"), method != "OPTIONS" {
            let presented = Self.bearerToken(from: headers["authorization"])
            guard let presented, Self.constantTimeEquals(presented, authToken) else {
                return .deny(
                    status: 401,
                    reason: "Unauthorized",
                    message: "Missing or wrong bearer token. Set VAPOR_BROWSER_TOKEN to the daemon's token."
                )
            }
        }

        return .allow
    }

    /// The `Access-Control-Allow-Origin` value to echo, if this request came from an allowed origin.
    public func corsOrigin(for headers: [String: String]) -> String? {
        guard let rawOrigin = headers["origin"] else { return nil }
        let origin = Self.normalizeOrigin(rawOrigin)
        return allowedOrigins.contains(origin) ? origin : nil
    }

    // MARK: - Normalization

    /// Lowercases and strips the port and IPv6 brackets: `LocalHost:7846` → `localhost`, `[::1]:7846` → `::1`.
    static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") {
            if let close = host.firstIndex(of: "]") {
                host = String(host[host.index(after: host.startIndex)..<close])
            }
            return host
        }
        // A bare IPv6 literal has more than one colon and no port to strip.
        if host.filter({ $0 == ":" }).count == 1, let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    static func normalizeOrigin(_ raw: String) -> String {
        var origin = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while origin.hasSuffix("/") {
            origin.removeLast()
        }
        return origin
    }

    static func pathOnly(_ path: String) -> String {
        path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
    }

    static func bearerToken(from header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var diff = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            diff |= x ^ y
        }
        return diff == 0 && a.count == b.count
    }

    /// Splits a comma-separated flag or environment value into its non-empty entries.
    public static func parseList(_ raw: String?) -> Set<String> {
        guard let raw else { return [] }
        return Set(
            raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }
}
