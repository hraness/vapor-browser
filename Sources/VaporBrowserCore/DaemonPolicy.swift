import Foundation

// MARK: - Page-initiated navigation

/// Which URLs web content may send a tab's main frame to.
///
/// A page that can move its own tab to `file:` or `data:` turns the agent's `eval` and `snapshot`
/// into a way to read local files, so pages may only navigate a tab (links, `location`,
/// `window.open`, `target="_blank"`) to `http:` and `https:` URLs, plus the inert `about:blank`.
/// URLs the agent asks for with `open` or `navigate` are not subject to this policy.
public enum WebNavigationPolicy {
    public static func allowsPageInitiatedNavigation(to url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https":
            return true
        case "about":
            return url.absoluteString.lowercased() == "about:blank"
        default:
            return false
        }
    }

    /// Popups (`window.open`, `target="_blank"`) are loaded into the opener's tab. Only http(s).
    public static func allowsPopup(to url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - Where the running bundle lives

public enum BundlePlacement {
    /// True when `bundlePath` (a `.app`) sits inside another app's bundle, such as
    /// `Vapor.app/Contents/Helpers/VaporBrowser.app`. The parent app owns updates there: a
    /// self-update would replace signed files inside the parent and break its code signature.
    public static func isEmbeddedInAnotherApp(bundlePath: String) -> Bool {
        let standardized = URL(fileURLWithPath: bundlePath).standardizedFileURL
        let components = standardized.deletingLastPathComponent().pathComponents
        // Any ancestor `X.app/Contents` means another bundle contains this one.
        for index in components.indices.dropLast() where components[index].lowercased().hasSuffix(".app") {
            if components[index + 1] == "Contents" {
                return true
            }
        }
        return false
    }

    /// Whether the in-app Sparkle updater may run for this bundle.
    public static func allowsSelfUpdate(bundlePath: String, hasBundleIdentifier: Bool) -> Bool {
        guard hasBundleIdentifier, URL(fileURLWithPath: bundlePath).pathExtension.lowercased() == "app" else {
            return false
        }
        return !isEmbeddedInAnotherApp(bundlePath: bundlePath)
    }
}

// MARK: - Launched with no arguments

public enum NoArgumentLaunch {
    public enum Action: Equatable, Sendable {
        /// A person ran the binary in a terminal: print help.
        case printHelp
        /// LaunchServices (Finder, Sparkle relaunch, `open`) started the app: ask launchd to
        /// start the installed service instead of exiting with the service down.
        case kickstartService
    }

    /// LaunchServices passes no arguments (or only a legacy `-psn_` one) and no terminal.
    public static func decide(
        arguments: [String],
        runningFromAppBundle: Bool,
        stdinIsTerminal: Bool,
        stdoutIsTerminal: Bool,
        launchAgentInstalled: Bool
    ) -> Action {
        let meaningful = arguments.filter { !$0.hasPrefix("-psn_") }
        guard meaningful.isEmpty,
              runningFromAppBundle,
              !stdinIsTerminal,
              !stdoutIsTerminal,
              launchAgentInstalled
        else {
            return .printHelp
        }
        return .kickstartService
    }
}

extension NoArgumentLaunch {
    /// `launchctl` arguments for the LaunchServices start. Sparkle relaunches the app this way
    /// after installing an update; launchd's KeepAlive may already have restarted the previous
    /// version before the new bundle was in place. When the running daemon reports a different
    /// version than this binary, and this binary is the one the LaunchAgent runs, restart the
    /// service (`-k`) so launchd loads the bundle on disk. A stray copy opened from elsewhere never
    /// restarts the service. Otherwise only start it if it is not running.
    public static func kickstartArguments(
        serviceTarget: String,
        runningVersion: String?,
        thisVersion: String,
        isServiceBinary: Bool = true
    ) -> [String] {
        if isServiceBinary, let runningVersion, runningVersion != thisVersion {
            return ["kickstart", "-k", serviceTarget]
        }
        return ["kickstart", serviceTarget]
    }
}

// MARK: - When a downloaded update may install

public enum UpdateInstallGate {
    /// Default quiet period: no tab used for this long before an update restarts the daemon.
    public static let defaultQuietMs: UInt64 = 5 * 60 * 1000

    /// An update restarts the daemon, closing every tab, so it waits until no window is visible
    /// or minimized, no handoff is open, nothing is in flight, and no tab was used within `quietMs`.
    public static func canInstallNow(tabs: [TabActivitySnapshot], nowMs: UInt64, quietMs: UInt64) -> Bool {
        tabs.allSatisfy { tab in
            !tab.isProtected && nowMs >= tab.lastActiveAtMs && nowMs - tab.lastActiveAtMs >= quietMs
        }
    }
}
