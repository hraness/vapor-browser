import Foundation
import VaporBrowserCore
import XCTest

final class LoginHandoffTests: XCTestCase {
    private func completed(_ status: String, tabId: String = "tab_7") -> JSONValue {
        .object(["status": .string(status), "tabId": .string(tabId),
                 "url": .string("https://example.invalid/account"), "title": .string("Signed in")])
    }

    func testLoginUsesPersistentHostAndPreservesCompletionStatuses() throws {
        for status in ["done", "cancelled"] {
            var commands: [DaemonCommand] = []
            var timeouts: [TimeInterval] = []
            let expected = completed(status)
            let result = LoginHandoff.run(profile: "work", url: "https://example.invalid/login", message: "Sign in") { command, timeout in
                commands.append(command)
                timeouts.append(timeout)
                if commands.count == 1 { return .success(.success(.object(["tabId": .string("tab_7")]))) }
                return .success(.success(expected))
            }
            XCTAssertEqual(try result.get(), expected)
            XCTAssertEqual(commands, [
                .openTab(url: "https://example.invalid/login", profile: "work", ephemeral: false, keepOpenOnTimeout: true),
                .showWindow(tabId: "tab_7", visible: true, message: "Sign in", wait: true),
            ])
            XCTAssertEqual(timeouts, [30, 3600])
        }
    }

    func testMissingDaemonOffersRecoveryAndAStartedHostCanBeRetried() throws {
        var calls = 0
        let unavailable = LoginHandoff.run(profile: "work", url: "about:blank", message: "Review") { _, _ in
            calls += 1
            return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost))
        }
        XCTAssertEqual(unavailable, .failure(.daemonUnavailable))
        XCTAssertEqual(calls, 1, "Do not open more tabs or wait after failed startup")
        XCTAssertTrue(LoginHandoffError.daemonUnavailable.localizedDescription.contains("vapor-browser serve"))
        XCTAssertTrue(LoginHandoffError.daemonUnavailable.localizedDescription.contains("vapor-browser service install"))

        var started = false
        let expected = completed("done")
        let retry = LoginHandoff.run(profile: "work", url: "about:blank", message: "Review") { command, _ in
            if case .openTab = command {
                started = true
                return .success(.success(.object(["tabId": .string("tab_7")])))
            }
            XCTAssertTrue(started)
            return .success(.success(expected))
        }
        XCTAssertEqual(try retry.get(), expected)
    }

    func testInvalidOpenResponseDoesNotStartAWait() {
        var calls = 0
        let result = LoginHandoff.run(profile: "work", url: "about:blank", message: "Review") { _, _ in
            calls += 1
            return .success(.success(.object([:])))
        }
        XCTAssertEqual(result, .failure(.invalidResponse))
        XCTAssertEqual(calls, 1)
    }

    func testHandoffResponseMustBelongToTheOpenedTab() {
        let result = LoginHandoff.run(profile: "work", url: "about:blank", message: "Review") { command, _ in
            if case .openTab = command { return .success(.success(.object(["tabId": .string("tab_7")]))) }
            return .success(.success(self.completed("done", tabId: "other-tab")))
        }
        XCTAssertEqual(result, .failure(.invalidResponse))
    }

    func testResolveTargetsRoutesDaemonEndpointAndPreservesLegacyLoginURLFlag() {
        let def = "http://127.0.0.1:7846"
        let both = LoginHandoff.resolveTargets(
            positionalURL: "https://example.invalid/login",
            urlFlag: "http://127.0.0.1:49175",
            defaultDaemonURL: def
        )
        XCTAssertEqual(both.pageURL, "https://example.invalid/login")
        XCTAssertEqual(both.daemonURL, "http://127.0.0.1:49175")

        let daemonOnly = LoginHandoff.resolveTargets(
            positionalURL: nil,
            urlFlag: "http://127.0.0.1:49175/mcp/",
            defaultDaemonURL: def
        )
        XCTAssertEqual(daemonOnly.pageURL, "about:blank")
        XCTAssertEqual(daemonOnly.daemonURL, "http://127.0.0.1:49175")

        let emptyInputs = LoginHandoff.resolveTargets(
            positionalURL: "   ",
            urlFlag: "",
            daemonURLFlag: "http://127.0.0.1:49175/mcp",
            defaultDaemonURL: def
        )
        XCTAssertEqual(emptyInputs.pageURL, "about:blank")
        XCTAssertEqual(emptyInputs.daemonURL, "http://127.0.0.1:49175")

        let legacyPage = LoginHandoff.resolveTargets(
            positionalURL: nil,
            urlFlag: "https://dash.cloudflare.com/login",
            defaultDaemonURL: def
        )
        XCTAssertEqual(legacyPage.pageURL, "https://dash.cloudflare.com/login")
        XCTAssertEqual(legacyPage.daemonURL, def)

        let explicitDaemon = LoginHandoff.resolveTargets(
            positionalURL: nil,
            urlFlag: "https://dash.cloudflare.com/login",
            daemonURLFlag: "http://127.0.0.1:49175",
            defaultDaemonURL: def
        )
        XCTAssertEqual(explicitDaemon.pageURL, "https://dash.cloudflare.com/login")
        XCTAssertEqual(explicitDaemon.daemonURL, "http://127.0.0.1:49175")
    }
}
