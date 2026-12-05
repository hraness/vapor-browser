import Foundation
import VaporBrowserCore
import XCTest

final class DaemonPolicyTests: XCTestCase {
    // MARK: - Page-initiated navigation

    func testPagesMayOnlyNavigateToHTTPAndHTTPS() {
        let allowed = ["http://example.com/", "https://example.com/a?b=c", "HTTPS://EXAMPLE.COM", "about:blank"]
        for raw in allowed {
            XCTAssertTrue(WebNavigationPolicy.allowsPageInitiatedNavigation(to: URL(string: raw)), raw)
        }
        let refused = [
            "file:///etc/hosts",
            "FILE:///private/tmp/secret.txt",
            "data:text/html,<script>alert(1)</script>",
            "javascript:document.title=1",
            "blob:https://example.com/0f3c",
            "about:srcdoc",
            "ftp://example.com/",
            "x-apple-helpviewer://open",
        ]
        for raw in refused {
            XCTAssertFalse(WebNavigationPolicy.allowsPageInitiatedNavigation(to: URL(string: raw)), raw)
        }
        XCTAssertFalse(WebNavigationPolicy.allowsPageInitiatedNavigation(to: nil))
    }

    func testPopupsOnlyLoadHTTPAndHTTPS() {
        XCTAssertTrue(WebNavigationPolicy.allowsPopup(to: URL(string: "https://example.com/next")))
        XCTAssertTrue(WebNavigationPolicy.allowsPopup(to: URL(string: "http://127.0.0.1:8080/")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "file:///private/tmp/secret.txt")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "data:text/plain,hi")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "javascript:void 0")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: URL(string: "about:blank")))
        XCTAssertFalse(WebNavigationPolicy.allowsPopup(to: nil))
    }

    // MARK: - Bundle placement (Sparkle)

    func testEmbeddedCopiesNeverSelfUpdate() {
        let embedded = [
            "/Applications/Vapor.app/Contents/Helpers/VaporBrowser.app",
            "/Users/someone/Applications/Vapor.app/Contents/Helpers/VaporBrowser.app/",
            "/Applications/Vapor.app/Contents/Library/LoginItems/VaporBrowser.app",
            "/Applications/Vapor.app/Contents/VaporBrowser.app",
        ]
        for path in embedded {
            XCTAssertTrue(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: path), path)
            XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: path, hasBundleIdentifier: true), path)
        }
    }

    func testStandaloneInstallSelfUpdates() {
        for path in ["/Applications/VaporBrowser.app", "/Users/someone/Applications/VaporBrowser.app"] {
            XCTAssertFalse(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: path), path)
            XCTAssertTrue(BundlePlacement.allowsSelfUpdate(bundlePath: path, hasBundleIdentifier: true), path)
        }
        // A bare binary or a bundle without an identifier has no updater.
        XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: "/usr/local/bin", hasBundleIdentifier: false))
        XCTAssertFalse(BundlePlacement.allowsSelfUpdate(bundlePath: "/Applications/VaporBrowser.app", hasBundleIdentifier: false))
        // A folder merely named like an app's Contents is not a bundle.
        XCTAssertFalse(BundlePlacement.isEmbeddedInAnotherApp(bundlePath: "/Users/someone/Contents/VaporBrowser.app"))
    }

    // MARK: - Launched with no arguments

    func testLaunchServicesStartKickstartsTheInstalledService() {
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .kickstartService
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: ["-psn_0_12345"], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .kickstartService
        )
    }

    func testTerminalOrUninstalledLaunchPrintsHelp() {
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: true, stdoutIsTerminal: true, launchAgentInstalled: true),
            .printHelp
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: false),
            .printHelp
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: [], runningFromAppBundle: false, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .printHelp
        )
        XCTAssertEqual(
            NoArgumentLaunch.decide(arguments: ["serve"], runningFromAppBundle: true, stdinIsTerminal: false, stdoutIsTerminal: false, launchAgentInstalled: true),
            .printHelp
        )
    }

    func testRelaunchRestartsAServiceRunningAnotherVersion() {
        let target = "gui/501/town.vapor.browser"
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.3", thisVersion: "0.4.4"),
            ["kickstart", "-k", target]
        )
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.4", thisVersion: "0.4.4"),
            ["kickstart", target]
        )
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: nil, thisVersion: "0.4.4"),
            ["kickstart", target]
        )
        // A copy that is not the service's binary never restarts the running service.
        XCTAssertEqual(
            NoArgumentLaunch.kickstartArguments(serviceTarget: target, runningVersion: "0.4.5", thisVersion: "0.4.4", isServiceBinary: false),
            ["kickstart", target]
        )
    }

    // MARK: - Update install gate

    func testUpdatesWaitUntilNobodyIsUsingTheDaemon() {
        let quiet: UInt64 = 300_000
        let now: UInt64 = 1_000_000
        XCTAssertTrue(UpdateInstallGate.canInstallNow(tabs: [], nowMs: now, quietMs: quiet))
        XCTAssertTrue(UpdateInstallGate.canInstallNow(
            tabs: [TabActivitySnapshot(tabId: "t", lastActiveAtMs: now - quiet)], nowMs: now, quietMs: quiet
        ))
        let blockers = [
            TabActivitySnapshot(tabId: "recent", lastActiveAtMs: now - 1_000),
            TabActivitySnapshot(tabId: "visible", lastActiveAtMs: 0, isVisible: true),
            TabActivitySnapshot(tabId: "minimized", lastActiveAtMs: 0, isMiniaturized: true),
            TabActivitySnapshot(tabId: "handoff", lastActiveAtMs: 0, hasActiveHandoff: true),
            TabActivitySnapshot(tabId: "busy", lastActiveAtMs: 0, isBusy: true),
            TabActivitySnapshot(tabId: "future", lastActiveAtMs: now + 1),
        ]
        for blocker in blockers {
            XCTAssertFalse(UpdateInstallGate.canInstallNow(
                tabs: [TabActivitySnapshot(tabId: "idle", lastActiveAtMs: 0), blocker], nowMs: now, quietMs: quiet
            ), blocker.tabId)
        }
    }

    func testTabInfoCarriesAnOptionalWarning() throws {
        let plain = try JSONEncoder().encode(BrowserTabInfo(tabId: "t", profile: "p", url: "u", title: "", epoch: 1))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("warning"))
        let warned = BrowserTabInfo(tabId: "t", profile: "p", url: "u", title: "", epoch: 1, warning: "slow")
        let decoded = try JSONDecoder().decode(BrowserTabInfo.self, from: JSONEncoder().encode(warned))
        XCTAssertEqual(decoded, warned)
        // Older daemons send no warning.
        let legacy = try JSONDecoder().decode(BrowserTabInfo.self, from: Data(#"{"tabId":"t","profile":"p","url":"u","title":"","epoch":1}"#.utf8))
        XCTAssertNil(legacy.warning)
    }

    func testAgentTargetMatchesWebKitRewrites() {
        func same(_ a: String, _ b: String) -> Bool {
            WebNavigationPolicy.isSameNavigationTarget(requested: URL(string: a)!, seen: URL(string: b)!)
        }
        XCTAssertTrue(same("file:/tmp/a%20b.html", "file:///tmp/a%20b.html"))
        XCTAssertTrue(same("file://localhost/tmp/x.html", "file:///tmp/x.html"))
        XCTAssertTrue(same("FILE:///tmp/x.html", "file:///tmp/x.html"))
        XCTAssertTrue(same("HTTPS://Example.COM/a%2fb", "https://example.com/a%2Fb"))
        XCTAssertTrue(same("data:text/html,%3ctitle%3eX", "data:text/html,%3Ctitle%3EX"))
        // Different targets stay different: path case, other files, other schemes.
        XCTAssertFalse(same("file:///tmp/x.html", "file:///tmp/X.html"))
        XCTAssertFalse(same("file:///tmp/x.html", "file:///etc/hosts"))
        XCTAssertFalse(same("https://example.com/", "data:text/html,hi"))
        XCTAssertFalse(same("data:text/html,a", "data:text/html,b"))
    }
}
