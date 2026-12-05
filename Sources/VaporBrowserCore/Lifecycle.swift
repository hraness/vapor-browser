import Foundation

// MARK: - Centralized Version

/// Centralized semantic version for `vapor-browser` core, daemon, CLI, and MCP server.
public enum VaporBrowserVersion {
    public static let current = "0.4.4"
    public static let buildNumber = "10"
}

// MARK: - Tab Activity & Reaper Policy

/// Point-in-time snapshot of a tab's activity and protection flags used by `TabReaperPolicy`.
public struct TabActivitySnapshot: Equatable, Sendable {
    public let tabId: String
    public let lastActiveAtMs: UInt64
    public let isVisible: Bool
    public let isBusy: Bool
    /// A person was handed this tab (`login`, `show`) and has not finished or cancelled.
    public let hasActiveHandoff: Bool
    /// The window is in the Dock. `NSWindow.isVisible` is false for it, but a person put it there.
    public let isMiniaturized: Bool

    public init(
        tabId: String,
        lastActiveAtMs: UInt64,
        isVisible: Bool = false,
        isBusy: Bool = false,
        hasActiveHandoff: Bool = false,
        isMiniaturized: Bool = false
    ) {
        self.tabId = tabId
        self.lastActiveAtMs = lastActiveAtMs
        self.isVisible = isVisible
        self.isBusy = isBusy
        self.hasActiveHandoff = hasActiveHandoff
        self.isMiniaturized = isMiniaturized
    }

    /// A tab a person may be using, or one with an operation in flight. Never reaped or evicted.
    public var isProtected: Bool {
        isVisible || isBusy || hasActiveHandoff || isMiniaturized
    }
}

/// Deterministic, zero-I/O policy for idle tab reaping, LRU tab-cap eviction,
/// and memory-pressure reclamation.
///
/// Protected tabs (`isProtected`: visible, minimized, in an active handoff, or busy) are NEVER
/// selected for reaping or eviction, so windows a person is using and in-flight operations survive.
public struct TabReaperPolicy: Equatable, Sendable {
    public static let defaultMaxTabs = 16
    public static let defaultIdleTTLMs: UInt64 = 30 * 60 * 1000

    public let maxTabs: Int
    public let idleTTLMs: UInt64

    public init(
        maxTabs: Int = TabReaperPolicy.defaultMaxTabs,
        idleTTLMs: UInt64 = TabReaperPolicy.defaultIdleTTLMs
    ) {
        self.maxTabs = max(1, maxTabs)
        self.idleTTLMs = idleTTLMs
    }

    /// Parses a human-friendly duration string into milliseconds.
    ///
    /// Supported formats:
    /// - `"0"` -> `0` (disables idle reaping)
    /// - `"30s"` -> `30_000`
    /// - `"15m"` -> `900_000`
    /// - `"2h"` -> `7_200_000`
    /// - `"1800"` (bare non-negative integer seconds) -> `1_800_000`
    ///
    /// Rejects negative values, fractional values, whitespace inside values, unknown units,
    /// empty strings, and integer overflow.
    public static func parseDurationMs(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        let numberPart: Substring
        let multiplierMs: UInt64

        if trimmed.hasSuffix("s") {
            numberPart = trimmed.dropLast()
            multiplierMs = 1_000
        } else if trimmed.hasSuffix("m") {
            numberPart = trimmed.dropLast()
            multiplierMs = 60 * 1_000
        } else if trimmed.hasSuffix("h") {
            numberPart = trimmed.dropLast()
            multiplierMs = 60 * 60 * 1_000
        } else {
            numberPart = trimmed[...]
            multiplierMs = 1_000
        }

        guard !numberPart.isEmpty else { return nil }
        for scalar in numberPart.unicodeScalars {
            guard scalar.value >= 0x30 && scalar.value <= 0x39 else {
                return nil
            }
        }

        guard let value = UInt64(numberPart) else { return nil }
        let (product, overflow) = value.multipliedReportingOverflow(by: multiplierMs)
        return overflow ? nil : product
    }

    /// Selects idle tabs eligible for reaping at `nowMs`, sorted deterministically
    /// by `(lastActiveAtMs, tabId)`.
    ///
    /// Returns `[]` when `idleTTLMs == 0`.
    public func selectIdleTabsToReap(tabs: [TabActivitySnapshot], nowMs: UInt64) -> [String] {
        guard idleTTLMs > 0 else { return [] }
        return tabs
            .filter { tab in
                !tab.isProtected
                    && nowMs >= tab.lastActiveAtMs
                    && (nowMs - tab.lastActiveAtMs) >= idleTTLMs
            }
            .sorted(by: Self.oldestFirst)
            .map(\.tabId)
    }

    /// Selects a single LRU eviction candidate when `tabs.count >= maxTabs`.
    ///
    /// Returns `nil` if under capacity or if every open tab is protected
    /// (windows a person is using are never evicted).
    public func selectEvictionCandidate(tabs: [TabActivitySnapshot]) -> String? {
        guard tabs.count >= maxTabs else { return nil }
        return tabs
            .filter { !$0.isProtected }
            .sorted(by: Self.oldestFirst)
            .first?
            .tabId
    }

    /// Selects tabs to reap under memory pressure (`critical == false` for warning,
    /// `critical == true` for critical).
    ///
    /// - Eligible tabs are unprotected (`!isProtected`), sorted oldest first.
    /// - On critical pressure: returns all eligible tabs.
    /// - On warning pressure: returns only eligible tabs idle for at least `idleTTLMs`.
    ///   With idle reaping disabled (`idleTTLMs == 0`), a warning reaps nothing.
    public func selectMemoryPressureTabsToReap(
        tabs: [TabActivitySnapshot],
        nowMs: UInt64,
        critical: Bool
    ) -> [String] {
        let eligible = tabs
            .filter { !$0.isProtected }
            .sorted(by: Self.oldestFirst)

        if critical {
            return eligible.map(\.tabId)
        }
        guard idleTTLMs > 0 else { return [] }
        return eligible
            .filter { nowMs >= $0.lastActiveAtMs && (nowMs - $0.lastActiveAtMs) >= idleTTLMs }
            .map(\.tabId)
    }

    private static func oldestFirst(_ lhs: TabActivitySnapshot, _ rhs: TabActivitySnapshot) -> Bool {
        if lhs.lastActiveAtMs != rhs.lastActiveAtMs {
            return lhs.lastActiveAtMs < rhs.lastActiveAtMs
        }
        return lhs.tabId < rhs.tabId
    }
}

// MARK: - Profile Index Store

/// Persistent index record tracking a known browser profile and its deterministic store UUID.
public struct ProfileIndexEntry: Codable, Equatable, Sendable {
    public let name: String
    public let storeId: String
    public var lastUsedAtMs: UInt64

    public init(name: String, storeId: String, lastUsedAtMs: UInt64) {
        self.name = name
        self.storeId = storeId
        self.lastUsedAtMs = lastUsedAtMs
    }
}

/// Atomic, resilient on-disk index of persistent browser profiles.
///
/// Ephemeral profiles (`ephemeral` / `ephemeral:*`) are never persisted.
public struct ProfileIndexStore: Sendable {
    private static let writeLock = NSLock()

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Resolves the default profile index path:
    /// `$XDG_STATE_HOME/vapor-browser/profiles.json` or `~/.local/state/vapor-browser/profiles.json`.
    public static func defaultFileURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let xdg = env["XDG_STATE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !xdg.isEmpty
        {
            return URL(fileURLWithPath: xdg, isDirectory: true)
                .appendingPathComponent("vapor-browser", isDirectory: true)
                .appendingPathComponent("profiles.json", isDirectory: false)
        }
        let homeURL: URL
        if let home = env["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !home.isEmpty
        {
            homeURL = URL(fileURLWithPath: home, isDirectory: true)
        } else {
            homeURL = FileManager.default.homeDirectoryForCurrentUser
        }
        return homeURL
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
            .appendingPathComponent("vapor-browser", isDirectory: true)
            .appendingPathComponent("profiles.json", isDirectory: false)
    }

    /// Loads known profile entries sorted deterministically by `name`.
    /// Returns `[]` if the file is missing or contains corrupt JSON (never crashes).
    public func load() -> [ProfileIndexEntry] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return []
        }
        guard let decoded = try? JSONDecoder().decode([ProfileIndexEntry].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.name < $1.name }
    }

    /// Records or updates `profile` with `nowMs` via an atomic read-merge-write.
    ///
    /// Ephemeral profiles (`StoreId.isEphemeralProfile`) are ignored and never written to disk.
    public func record(profile: String, nowMs: UInt64) throws {
        if StoreId.isEphemeralProfile(profile) {
            return
        }
        let normalized = try StoreId.normalizeProfile(profile)
        let storeId = StoreId.uuid(for: normalized).uuidString

        try Self.withLock {
            var entriesByName: [String: ProfileIndexEntry] = [:]
            for existing in load() {
                entriesByName[existing.name] = existing
            }
            entriesByName[normalized] = ProfileIndexEntry(
                name: normalized,
                storeId: storeId,
                lastUsedAtMs: nowMs
            )

            let sorted = entriesByName.values.sorted { $0.name < $1.name }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(sorted)

            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        }
    }

    private static func withLock<T>(_ body: () throws -> T) rethrows -> T {
        writeLock.lock()
        defer { writeLock.unlock() }
        return try body()
    }
}

// MARK: - LaunchAgent Configuration

/// Error returned when validating a `LaunchAgentConfig` binary path.
public struct LaunchAgentValidationError: Error, Equatable, LocalizedError, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Helpers for generating and validating the macOS user LaunchAgent plist for `vapor-browser`.
public struct LaunchAgentConfig: Equatable, Sendable {
    public static let label = "town.vapor.browser"

    public init() {}

    /// Default LaunchAgent plist path: `~/Library/LaunchAgents/town.vapor.browser.plist`.
    public static func defaultPlistURL(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDir
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist", isDirectory: false)
    }

    /// Default LaunchAgent log path: `~/Library/Logs/vapor-browser.log`.
    public static func defaultLogURL(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDir
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("vapor-browser.log", isDirectory: false)
    }

    /// Validates a binary path before embedding it in a LaunchAgent plist.
    ///
    /// Rejects empty paths and paths inside a Swift `/.build/` directory unless
    /// `allowBuildDir` is explicitly `true`.
    public static func validateBinaryPath(
        _ path: String,
        allowBuildDir: Bool = false
    ) -> Result<String, LaunchAgentValidationError> {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(LaunchAgentValidationError("Binary path must not be empty."))
        }
        if !allowBuildDir && trimmed.contains("/.build/") {
            return .failure(
                LaunchAgentValidationError(
                    "Binary path '\(trimmed)' points inside a '.build/' directory; install a stable binary or pass allowBuildDir: true."
                )
            )
        }
        return .success(trimmed)
    }

    /// Renders a valid Apple property list XML document for the `town.vapor.browser` LaunchAgent.
    ///
    /// `KeepAlive` is unconditionally `true`: launchd restarts the daemon after any exit, including
    /// a clean one (an update installed on quit, or a quit that got past the daemon). Stop it with
    /// `vapor-browser service uninstall` or `launchctl bootout`.
    public static func renderPlistXML(
        binaryPath: String,
        listen: String = "127.0.0.1:7846",
        maxTabs: Int = TabReaperPolicy.defaultMaxTabs,
        idleTTL: String = "30m",
        logPath: String,
        extraArguments: [String] = []
    ) -> String {
        let args = [
            binaryPath,
            "serve",
            "--listen",
            listen,
            "--max-tabs",
            String(max(1, maxTabs)),
            "--idle-ttl",
            idleTTL,
        ] + extraArguments
        let renderedArgs = args
            .map { "        <string>\(xmlEscape($0))</string>" }
            .joined(separator: "\n")

        let escapedLabel = xmlEscape(label)
        let escapedLog = xmlEscape(logPath)

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(escapedLabel)</string>
            <key>ProgramArguments</key>
            <array>
        \(renderedArgs)
            </array>
            <key>LimitLoadToSessionType</key>
            <string>Aqua</string>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardOutPath</key>
            <string>\(escapedLog)</string>
            <key>StandardErrorPath</key>
            <string>\(escapedLog)</string>
        </dict>
        </plist>
        """
    }

    private static func xmlEscape(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.append(ch)
            }
        }
        return out
    }
}
