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
    public static func run(
        profile: String, url: String, message: String,
        request: (DaemonCommand, TimeInterval) -> Result<DaemonResult, Error>
    ) -> Result<JSONValue, LoginHandoffError> {
        let opened: DaemonResult
        switch request(.openTab(url: url, profile: profile, ephemeral: false), 30) {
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
