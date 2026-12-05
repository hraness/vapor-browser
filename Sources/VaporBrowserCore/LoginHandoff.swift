import Foundation

public enum LoginHandoffError: Error, LocalizedError, Equatable {
    case daemonUnavailable
    case rejected(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable:
            return "The Browser daemon is unavailable. Start it on its Mac with `vapor-browser serve` or `vapor-browser service install`, then retry login."
        case .rejected(let message):
            return message
        case .invalidResponse:
            return "The Browser daemon returned an invalid login response. Update the daemon and retry login."
        }
    }
}

/// A login window belongs to the persistent Browser host, allowing this CLI
/// request to finish while the same authenticated page stays open.
public enum LoginHandoff {
    /// Resolves `(pageURL, daemonURL)` for `vapor-browser login <profile> [url] [--url ...] [--daemon-url ...]`,
    /// honoring explicit `--url http://host:port` daemon endpoints while keeping legacy
    /// `vapor-browser login <profile> --url https://...` invocations from posting RPCs to websites.
    public static func resolveTargets(
        positionalURL: String?,
        urlFlag: String?,
        daemonURLFlag: String? = nil,
        defaultDaemonURL: String
    ) -> (pageURL: String, daemonURL: String) {
        let pos = nonEmpty(positionalURL)
        let flag = nonEmpty(urlFlag)
        let explicitDaemon = nonEmpty(daemonURLFlag)
        let fallbackDaemon = normalizeDaemonBaseURL(nonEmpty(defaultDaemonURL) ?? defaultDaemonURL)

        if let explicitDaemon {
            return (pos ?? flag ?? "about:blank", normalizeDaemonBaseURL(explicitDaemon))
        }
        if let pos {
            return (pos, normalizeDaemonBaseURL(flag ?? fallbackDaemon))
        }
        if let flag {
            if isDaemonEndpoint(flag) {
                return ("about:blank", normalizeDaemonBaseURL(flag))
            }
            return (flag, fallbackDaemon)
        }
        return ("about:blank", fallbackDaemon)
    }

    public static func normalizeDaemonBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.lowercased().hasSuffix("/mcp") {
            trimmed = String(trimmed.dropLast(4))
            while trimmed.hasSuffix("/") {
                trimmed.removeLast()
            }
        }
        return trimmed
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func isDaemonEndpoint(_ raw: String) -> Bool {
        let trimmed = normalizeDaemonBaseURL(raw)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "http",
              let host = url.host, !host.isEmpty,
              url.port != nil,
              url.path.isEmpty,
              url.query == nil,
              url.fragment == nil
        else {
            return false
        }
        return true
    }

    public static func run(
        profile: String, url: String, message: String,
        request: (DaemonCommand, TimeInterval) -> Result<DaemonResult, Error>
    ) -> Result<JSONValue, LoginHandoffError> {
        let opened: DaemonResult
        switch request(.openTab(url: url, profile: profile, ephemeral: false, keepOpenOnTimeout: true), 30) {
        case .failure: return .failure(.daemonUnavailable)
        case .success(let value): opened = value
        }
        guard opened.ok else { return .failure(.rejected(opened.error ?? "Could not open the login page.")) }
        guard let tabId = opened.data?["tabId"]?.stringValue, !tabId.isEmpty else {
            return .failure(.invalidResponse)
        }
        switch request(.showWindow(tabId: tabId, visible: true, message: message, wait: true), 3600) {
        case .failure: return .failure(.daemonUnavailable)
        case .success(let value):
            guard value.ok else { return .failure(.rejected(value.error ?? "Could not complete the handoff.")) }
            guard let data = value.data,
                  let status = data["status"]?.stringValue,
                  status == "done" || status == "cancelled",
                  data["tabId"]?.stringValue == tabId,
                  data["url"]?.stringValue != nil,
                  data["title"]?.stringValue != nil
            else { return .failure(.invalidResponse) }
            return .success(data)
        }
    }
}
