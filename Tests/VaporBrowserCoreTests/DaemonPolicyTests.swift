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
}
