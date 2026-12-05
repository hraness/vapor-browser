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
                .openTab(url: "https://example.invalid/login", profile: "work", ephemeral: false),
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
}
