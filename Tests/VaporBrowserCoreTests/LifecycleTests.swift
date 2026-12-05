import Foundation
import VaporBrowserCore
import XCTest

final class LifecycleTests: XCTestCase {
    // MARK: - Version

    func testCentralizedVersionConstant() {
        XCTAssertEqual(VaporBrowserVersion.current, "0.4.4")
        XCTAssertEqual(VaporBrowserVersion.buildNumber, "10")
    }

    // MARK: - TabReaperPolicy

    func testParseDurationMs() {
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("0"), 0)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("0s"), 0)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("0m"), 0)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("30s"), 30_000)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("15m"), 900_000)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("2h"), 7_200_000)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("1800"), 1_800_000)
        XCTAssertEqual(TabReaperPolicy.parseDurationMs("  45S \n"), 45_000)

        let invalid = [
            "",
            "   ",
            "-1",
            "-30s",
            "+10s",
            "1.5m",
            "15 m",
            "15x",
            "abc",
            "s",
            "m",
            "h",
            "999999999999999999999h",
        ]
        for raw in invalid {
            XCTAssertNil(TabReaperPolicy.parseDurationMs(raw), "Expected nil for '\(raw)'")
        }
    }

    func testPolicyClampsMaxTabsMinimum() {
        let policy = TabReaperPolicy(maxTabs: 0, idleTTLMs: 1_000)
        XCTAssertEqual(policy.maxTabs, 1)
        let negative = TabReaperPolicy(maxTabs: -5, idleTTLMs: 1_000)
        XCTAssertEqual(negative.maxTabs, 1)
    }

    func testSelectIdleTabsToReap() {
        let tabs = [
            TabActivitySnapshot(tabId: "tab_b", lastActiveAtMs: 1_000, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_a", lastActiveAtMs: 1_000, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_vis", lastActiveAtMs: 500, isVisible: true, isBusy: false),
            TabActivitySnapshot(tabId: "tab_busy", lastActiveAtMs: 500, isVisible: false, isBusy: true),
            TabActivitySnapshot(tabId: "tab_fresh", lastActiveAtMs: 9_500, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_future", lastActiveAtMs: 15_000, isVisible: false, isBusy: false),
        ]

        let policy = TabReaperPolicy(maxTabs: 16, idleTTLMs: 5_000)
        let toReap = policy.selectIdleTabsToReap(tabs: tabs, nowMs: 10_000)
        XCTAssertEqual(toReap, ["tab_a", "tab_b"])

        // Disabled TTL (0) never reaps.
        let disabled = TabReaperPolicy(maxTabs: 16, idleTTLMs: 0)
        XCTAssertEqual(disabled.selectIdleTabsToReap(tabs: tabs, nowMs: 100_000), [])
    }

    func testSelectEvictionCandidateProtectsVisibleAndBusyTabs() {
        let policy = TabReaperPolicy(maxTabs: 3, idleTTLMs: 60_000)

        // Under capacity -> nil
        let underCap = [
            TabActivitySnapshot(tabId: "tab_1", lastActiveAtMs: 100, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_2", lastActiveAtMs: 200, isVisible: false, isBusy: false),
        ]
        XCTAssertNil(policy.selectEvictionCandidate(tabs: underCap))

        // At capacity -> picks oldest eligible (tie-breaking by tabId)
        let atCap = [
            TabActivitySnapshot(tabId: "tab_vis", lastActiveAtMs: 10, isVisible: true, isBusy: false),
            TabActivitySnapshot(tabId: "tab_busy", lastActiveAtMs: 20, isVisible: false, isBusy: true),
            TabActivitySnapshot(tabId: "tab_b", lastActiveAtMs: 100, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_a", lastActiveAtMs: 100, isVisible: false, isBusy: false),
        ]
        XCTAssertEqual(policy.selectEvictionCandidate(tabs: atCap), "tab_a")

        // All visible or busy -> nil (never kill visible/busy user windows!)
        let allProtected = [
            TabActivitySnapshot(tabId: "tab_1", lastActiveAtMs: 10, isVisible: true, isBusy: false),
            TabActivitySnapshot(tabId: "tab_2", lastActiveAtMs: 20, isVisible: false, isBusy: true),
            TabActivitySnapshot(tabId: "tab_3", lastActiveAtMs: 30, isVisible: true, isBusy: true),
        ]
        XCTAssertNil(policy.selectEvictionCandidate(tabs: allProtected))
    }

    func testSelectMemoryPressureTabsToReapWarningVsCritical() {
        let policy = TabReaperPolicy(maxTabs: 16, idleTTLMs: 60_000)
        let tabs = [
            TabActivitySnapshot(tabId: "tab_vis", lastActiveAtMs: 1_000, isVisible: true, isBusy: false),
            TabActivitySnapshot(tabId: "tab_busy", lastActiveAtMs: 1_000, isVisible: false, isBusy: true),
            TabActivitySnapshot(tabId: "tab_old_1", lastActiveAtMs: 10_000, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_old_2", lastActiveAtMs: 30_000, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_mid", lastActiveAtMs: 50_000, isVisible: false, isBusy: false),
            TabActivitySnapshot(tabId: "tab_recent", lastActiveAtMs: 90_000, isVisible: false, isBusy: false),
        ]

        // Warning at nowMs=100_000: only tabs idle for the full TTL (60s) -> tab_old_1 (90s), tab_old_2 (70s).
        let warnAged = policy.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 100_000, critical: false)
        XCTAssertEqual(warnAged, ["tab_old_1", "tab_old_2"])

        // Critical at nowMs=100_000: ALL unprotected tabs sorted oldest first.
        let critical = policy.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 100_000, critical: true)
        XCTAssertEqual(critical, ["tab_old_1", "tab_old_2", "tab_mid", "tab_recent"])

        // A warning never falls back to evicting recently used tabs.
        let freshTabs = [
            TabActivitySnapshot(tabId: "tab_4", lastActiveAtMs: 99_400),
            TabActivitySnapshot(tabId: "tab_1", lastActiveAtMs: 99_100),
            TabActivitySnapshot(tabId: "tab_3", lastActiveAtMs: 99_300),
            TabActivitySnapshot(tabId: "tab_2", lastActiveAtMs: 99_200),
        ]
        XCTAssertEqual(policy.selectMemoryPressureTabsToReap(tabs: freshTabs, nowMs: 100_000, critical: false), [])

        // With idle reaping disabled, a warning reaps nothing; critical still reclaims.
        let noTTL = TabReaperPolicy(maxTabs: 16, idleTTLMs: 0)
        XCTAssertEqual(noTTL.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 10_000_000, critical: false), [])
        XCTAssertEqual(noTTL.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 100_000, critical: true).count, 4)
    }

    func testMinimizedAndHandoffTabsAreNeverReapedOrEvicted() {
        let policy = TabReaperPolicy(maxTabs: 3, idleTTLMs: 1_000)
        let tabs = [
            TabActivitySnapshot(tabId: "tab_min", lastActiveAtMs: 0, isMiniaturized: true),
            TabActivitySnapshot(tabId: "tab_handoff", lastActiveAtMs: 0, hasActiveHandoff: true),
            TabActivitySnapshot(tabId: "tab_idle", lastActiveAtMs: 10),
        ]
        XCTAssertTrue(tabs[0].isProtected)
        XCTAssertTrue(tabs[1].isProtected)
        XCTAssertFalse(tabs[2].isProtected)
        XCTAssertEqual(policy.selectIdleTabsToReap(tabs: tabs, nowMs: 1_000_000), ["tab_idle"])
        XCTAssertEqual(policy.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 1_000_000, critical: true), ["tab_idle"])
        XCTAssertEqual(policy.selectMemoryPressureTabsToReap(tabs: tabs, nowMs: 1_000_000, critical: false), ["tab_idle"])
        XCTAssertEqual(policy.selectEvictionCandidate(tabs: tabs), "tab_idle")
        XCTAssertNil(policy.selectEvictionCandidate(tabs: Array(tabs.prefix(2)) + [
            TabActivitySnapshot(tabId: "tab_busy", lastActiveAtMs: 0, isBusy: true),
        ]))
    }

    // MARK: - ProfileIndexStore

    func testProfileIndexStoreDefaultFileURL() {
        let withXDG = ProfileIndexStore.defaultFileURL(env: [
            "XDG_STATE_HOME": "/tmp/custom-state",
            "HOME": "/Users/tester",
        ])
        XCTAssertEqual(withXDG.path, "/tmp/custom-state/vapor-browser/profiles.json")

        let withoutXDG = ProfileIndexStore.defaultFileURL(env: [
            "HOME": "/Users/tester",
        ])
        XCTAssertEqual(withoutXDG.path, "/Users/tester/.local/state/vapor-browser/profiles.json")
    }

    func testProfileIndexStoreMissingCorruptAndEphemeral() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-profile-index-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("profiles.json")
        let store = ProfileIndexStore(fileURL: fileURL)

        // Missing file returns [] cleanly.
        XCTAssertEqual(store.load(), [])

        // Ephemeral profiles are never persisted.
        try store.record(profile: "ephemeral", nowMs: 1_000)
        try store.record(profile: "ephemeral:tab_1", nowMs: 2_000)
        try store.record(profile: "EPHEMERAL:tab_2", nowMs: 3_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(store.load(), [])

        // Corrupt JSON recovers cleanly (returns [] on load, then overwrites on record).
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try Data("{not valid json!!!".utf8).write(to: fileURL)
        XCTAssertEqual(store.load(), [])

        try store.record(profile: "work", nowMs: 5_000)
        try store.record(profile: "default", nowMs: 4_000)
        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.name), ["default", "work"])
        XCTAssertEqual(loaded.first(where: { $0.name == "work" })?.storeId, StoreId.uuid(for: "work").uuidString)
        XCTAssertEqual(loaded.first(where: { $0.name == "work" })?.lastUsedAtMs, 5_000)
    }

    func testProfileIndexStoreConcurrentReadMergeWrite() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vapor-profile-concurrent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("profiles.json")
        let profileNames = (1...20).map { String(format: "profile_%02d", $0) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (idx, name) in profileNames.enumerated() {
                group.addTask {
                    let store = ProfileIndexStore(fileURL: fileURL)
                    try store.record(profile: name, nowMs: UInt64(1_000 + idx))
                }
            }
            try await group.waitForAll()
        }

        let store = ProfileIndexStore(fileURL: fileURL)
        let loaded = store.load()
        XCTAssertEqual(loaded.map(\.name), profileNames.sorted())
    }

    // MARK: - LaunchAgentConfig

    func testLaunchAgentConfigPathsAndValidation() {
        let fakeHome = URL(fileURLWithPath: "/Users/alice", isDirectory: true)
        XCTAssertEqual(LaunchAgentConfig.label, "town.vapor.browser")
        XCTAssertEqual(
            LaunchAgentConfig.defaultPlistURL(homeDir: fakeHome).path,
            "/Users/alice/Library/LaunchAgents/town.vapor.browser.plist"
        )
        XCTAssertEqual(
            LaunchAgentConfig.defaultLogURL(homeDir: fakeHome).path,
            "/Users/alice/Library/Logs/vapor-browser.log"
        )

        if case .failure = LaunchAgentConfig.validateBinaryPath("") {
            // expected
        } else {
            XCTFail("Expected empty binary path to fail")
        }

        let buildPath = "/Users/alice/src/vapor-browser/.build/release/vapor-browser"
        if case .failure = LaunchAgentConfig.validateBinaryPath(buildPath) {
            // expected
        } else {
            XCTFail("Expected /.build/ binary path to fail by default")
        }

        XCTAssertEqual(
            LaunchAgentConfig.validateBinaryPath(buildPath, allowBuildDir: true),
            .success(buildPath)
        )
        XCTAssertEqual(
            LaunchAgentConfig.validateBinaryPath("/usr/local/bin/vapor-browser"),
            .success("/usr/local/bin/vapor-browser")
        )
    }

    func testLaunchAgentRenderPlistXMLCarriesExtraArguments() throws {
        let xml = LaunchAgentConfig.renderPlistXML(
            binaryPath: "/usr/local/bin/vapor-browser",
            listen: "100.64.0.7:7846",
            maxTabs: 16,
            idleTTL: "30m",
            logPath: "/tmp/vapor-browser.log",
            extraArguments: ["--auth-token-file", "/Users/a&b/token", "--allow-host", "mac.tailnet.ts.net"]
        )
        let parsed = try PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil)
        let arguments = try XCTUnwrap((parsed as? [String: Any])?["ProgramArguments"] as? [String])
        XCTAssertEqual(arguments.first, "/usr/local/bin/vapor-browser")
        XCTAssertEqual(
            Array(arguments.suffix(4)),
            ["--auth-token-file", "/Users/a&b/token", "--allow-host", "mac.tailnet.ts.net"]
        )
        XCTAssertFalse(arguments.contains("--auth-token"), "The token itself must never be written to the plist.")
    }

    func testLaunchAgentRenderPlistXMLValidityAndEscaping() throws {
        let specialBinary = "/Users/a&b/<vapor>/bin/vapor-browser"
        let specialLog = "/Users/a&b/Logs/vapor's \"browser\".log"
        let xml = LaunchAgentConfig.renderPlistXML(
            binaryPath: specialBinary,
            listen: "127.0.0.1:7846",
            maxTabs: 24,
            idleTTL: "45m",
            logPath: specialLog
        )

        // Must escape special characters in raw XML text.
        XCTAssertTrue(xml.contains("&amp;"))
        XCTAssertTrue(xml.contains("&lt;vapor&gt;"))
        XCTAssertTrue(xml.contains("&apos;"))
        XCTAssertTrue(xml.contains("&quot;"))

        // Must parse cleanly as an Apple property list.
        let data = Data(xml.utf8)
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = parsed as? [String: Any] else {
            XCTFail("Rendered plist did not decode to dictionary")
            return
        }

        XCTAssertEqual(dict["Label"] as? String, "town.vapor.browser")
        XCTAssertEqual(dict["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual(dict["ProcessType"] as? String, "Interactive")
        XCTAssertEqual(dict["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(dict["StandardOutPath"] as? String, specialLog)
        XCTAssertEqual(dict["StandardErrorPath"] as? String, specialLog)

        // launchd restarts the daemon after any exit, including a clean one (an update installed
        // on quit). `SuccessfulExit = false` left it down after an exit 0.
        XCTAssertEqual(dict["KeepAlive"] as? Bool, true)

        let args = dict["ProgramArguments"] as? [String]
        XCTAssertEqual(args, [
            specialBinary,
            "serve",
            "--listen",
            "127.0.0.1:7846",
            "--max-tabs",
            "24",
            "--idle-ttl",
            "45m",
        ])
    }

    // MARK: - BrowserSessionLedger v1.2 Enhancements

    func testLedgerRecordTraceFalseEnforcesInvariantsWithoutMemoryGrowth() throws {
        var ledger = BrowserSessionLedger(recordTrace: false)
        let tab = try ledger.openTab(url: "https://example.com", profile: "work")
        XCTAssertTrue(ledger.trace.isEmpty)

        let snap = try ledger.recordSnapshot(tabId: tab.tabId, url: tab.url, title: "Home", refs: ["@e1"])
        XCTAssertEqual(snap.epoch, 1)
        XCTAssertTrue(ledger.trace.isEmpty)

        _ = try ledger.validateAction(tabId: tab.tabId, ref: "@e1", expectedEpoch: 1, expectedProfile: "work")
        XCTAssertTrue(ledger.trace.isEmpty)

        // Navigate increments epoch; stale epoch still rejected even with recordTrace == false.
        _ = try ledger.navigate(tabId: tab.tabId, url: "https://example.com/next", expectedProfile: "work")
        XCTAssertThrowsError(
            try ledger.validateAction(tabId: tab.tabId, ref: "@e1", expectedEpoch: 1)
        ) { err in
            XCTAssertEqual(err as? SessionError, .staleEpoch(tabId: tab.tabId, expectedEpoch: 1, currentEpoch: 2))
        }

        _ = try ledger.closeTab(tabId: tab.tabId, expectedProfile: "work")
        XCTAssertThrowsError(try ledger.navigate(tabId: tab.tabId, url: "https://example.com/after")) { err in
            XCTAssertEqual(err as? SessionError, .tabClosed(tabId: tab.tabId))
        }

        XCTAssertTrue(ledger.trace.isEmpty)
        XCTAssertTrue(ledger.checkInvariants().isEmpty)
    }

    func testLedgerEphemeralTabIsolationAndMutualExclusivity() throws {
        var ledger = BrowserSessionLedger()

        // Mutually exclusive: profile + ephemeral: true must throw.
        XCTAssertThrowsError(
            try ledger.openTab(url: "https://example.com", profile: "work", ephemeral: true)
        ) { err in
            guard case SessionError.invalidProfile = err else {
                XCTFail("Expected SessionError.invalidProfile, got \(err)")
                return
            }
        }

        // Ephemeral tabs each get their own isolated "ephemeral:<tabId>" profile.
        let e1 = try ledger.openTab(url: "https://a.example", ephemeral: true)
        let e2 = try ledger.openTab(url: "https://b.example", ephemeral: true)

        XCTAssertEqual(e1.profile, "ephemeral:\(e1.tabId)")
        XCTAssertEqual(e2.profile, "ephemeral:\(e2.tabId)")
        XCTAssertNotEqual(e1.profile, e2.profile)
        XCTAssertTrue(StoreId.isEphemeralProfile(e1.profile))

        // Cross-profile isolation holds between two ephemeral tabs.
        _ = try ledger.navigate(tabId: e1.tabId, url: "https://a.example/2", expectedProfile: e1.profile)
        XCTAssertThrowsError(
            try ledger.navigate(tabId: e1.tabId, url: "https://a.example/3", expectedProfile: e2.profile)
        ) { err in
            guard case SessionError.profileMismatch = err else {
                XCTFail("Expected profileMismatch, got \(err)")
                return
            }
        }

        // Listing by ephemeral profile returns only that tab.
        XCTAssertEqual(ledger.listTabs(profile: e1.profile).map(\.tabId), [e1.tabId])
        XCTAssertTrue(ledger.checkInvariants().isEmpty)
    }
}
