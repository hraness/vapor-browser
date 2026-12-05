import Foundation
import VaporBrowserCore
import XCTest

final class RequestAdmissionTests: XCTestCase {
    private let local = RequestAdmission(listenHost: "127.0.0.1")

    private func decision(
        _ admission: RequestAdmission,
        method: String = "POST",
        path: String = "/rpc",
        headers: [String: String]
    ) -> RequestAdmission.Decision {
        admission.evaluate(method: method, path: path, headers: headers)
    }

    private func status(_ decision: RequestAdmission.Decision) -> Int? {
        if case .deny(let status, _, _) = decision { return status }
        return nil
    }

    // MARK: - Ordinary clients

    func testCLIAndMCPClientsWithoutOriginAreAllowed() {
        XCTAssertEqual(decision(local, headers: ["host": "127.0.0.1:7846", "content-type": "application/json"]), .allow)
        XCTAssertEqual(decision(local, headers: ["host": "localhost:7846"]), .allow)
        XCTAssertEqual(decision(local, headers: ["host": "[::1]:7846"]), .allow)
    }

    func testMissingOrMalformedHostIsRefused() {
        XCTAssertEqual(status(decision(local, method: "GET", path: "/health", headers: [:])), 400)
        XCTAssertEqual(status(decision(local, headers: ["host": ""])), 400)
        for host in [
            "127.0.0.1:7846.evil.example", "127.0.0.1:evil.example", "localhost:x@evil.example",
            "[::1]evil.example", "[localhost]", "localhost:", "localhost:70000000", " localhost",
            "evil.example/127.0.0.1", "127.0.0.1:78 46",
        ] {
            XCTAssertEqual(status(decision(local, headers: ["host": host])), 400, "Host \(host) must be rejected as malformed")
        }
    }

    func testHostsABrowserCouldSendForOtherNamesAreRefused() {
        for host in ["0.0.0.0:7846", "2130706433", "0x7f000001", "[::ffff:127.0.0.1]:7846", "127.0.0.2", "a.localhost"] {
            XCTAssertEqual(status(decision(local, headers: ["host": host])), 403, "Host \(host) must not be served")
        }
    }

    func testOnlyRealWebOriginsCanBeAllowed() {
        XCTAssertEqual(
            RequestAdmission.invalidOrigins(in: ["null", "*", "localhost:6274", "file://", "http://ok.example:8080", "https://ok.example/"]),
            ["*", "file://", "localhost:6274", "null"]
        )
        XCTAssertEqual(RequestAdmission.invalidOrigins(in: []), [])
    }

    // MARK: - Web pages

    func testAnyWebPageOriginIsRefused() {
        for origin in ["https://evil.example", "http://localhost:3000", "http://127.0.0.1:7846", "null"] {
            let result = decision(local, headers: ["host": "127.0.0.1:7846", "origin": origin])
            XCTAssertEqual(status(result), 403, "Origin \(origin) must not reach the daemon")
        }
    }

    func testSimpleFormPostFromAWebPageIsRefused() {
        // No preflight is sent for text/plain, so the POST itself must be refused.
        let result = decision(local, headers: [
            "host": "127.0.0.1:7846",
            "origin": "https://evil.example",
            "content-type": "text/plain",
        ])
        XCTAssertEqual(status(result), 403)
    }

    func testBrowserSubresourceWithoutOriginIsRefused() {
        let cross = decision(local, method: "GET", path: "/profiles", headers: [
            "host": "127.0.0.1:7846", "sec-fetch-site": "cross-site",
        ])
        XCTAssertEqual(status(cross), 403)
        let sameSite = decision(local, method: "GET", path: "/profiles", headers: [
            "host": "localhost:7846", "sec-fetch-site": "same-site",
        ])
        XCTAssertEqual(status(sameSite), 403)
        // Typing the health URL into an address bar is harmless and stays allowed.
        let typed = decision(local, method: "GET", path: "/health", headers: [
            "host": "127.0.0.1:7846", "sec-fetch-site": "none",
        ])
        XCTAssertEqual(typed, .allow)
    }

    func testPreflightIsRefused() {
        let withOrigin = decision(local, method: "OPTIONS", headers: [
            "host": "127.0.0.1:7846", "origin": "https://evil.example",
        ])
        XCTAssertEqual(status(withOrigin), 403)
        let bare = decision(local, method: "OPTIONS", headers: ["host": "127.0.0.1:7846"])
        XCTAssertEqual(status(bare), 403)
    }

    func testAllowedOriginIsAcceptedAndEchoedExactly() {
        let admission = RequestAdmission(listenHost: "127.0.0.1", allowedOrigins: ["http://localhost:6274/"])
        let headers = ["host": "127.0.0.1:7846", "origin": "http://LOCALHOST:6274"]
        XCTAssertEqual(decision(admission, headers: headers), .allow)
        XCTAssertEqual(decision(admission, method: "OPTIONS", headers: headers), .allow)
        XCTAssertEqual(admission.corsOrigin(for: headers), "http://localhost:6274")
        XCTAssertNil(admission.corsOrigin(for: ["origin": "https://evil.example"]))
        XCTAssertNil(local.corsOrigin(for: headers), "No origin is echoed unless the operator allowed it")
    }

    // MARK: - DNS rebinding

    func testUnexpectedHostIsRefused() {
        XCTAssertEqual(status(decision(local, headers: ["host": "evil.example:7846"])), 403)
        XCTAssertEqual(status(decision(local, headers: ["host": "127.0.0.1.evil.example"])), 403)
        XCTAssertEqual(status(decision(local, headers: ["host": "sub.localhost:7846"])), 403)
        XCTAssertEqual(status(decision(local, headers: ["host": "localhost.evil.example:7846"])), 403)
    }

    func testListenHostAndAllowedHostsAreServed() {
        let tailnet = RequestAdmission(
            listenHost: "100.64.0.7",
            allowedHosts: ["Studio.Tailnet.ts.net"],
            authToken: "s3cret"
        )
        let auth = ["authorization": "Bearer s3cret"]
        XCTAssertEqual(decision(tailnet, headers: auth.merging(["host": "100.64.0.7:7846"]) { $1 }), .allow)
        XCTAssertEqual(decision(tailnet, headers: auth.merging(["host": "studio.tailnet.ts.net:7846"]) { $1 }), .allow)
        XCTAssertEqual(decision(tailnet, headers: auth.merging(["host": "studio.tailnet.ts.net."]) { $1 }), .allow)
        XCTAssertEqual(status(decision(tailnet, headers: auth.merging(["host": "other.tailnet.ts.net"]) { $1 })), 403)
    }

    // MARK: - Token

    func testTokenIsRequiredOnEveryRouteExceptHealth() {
        let admission = RequestAdmission(listenHost: "100.64.0.7", authToken: "s3cret")
        let host = ["host": "100.64.0.7:7846"]
        XCTAssertEqual(status(decision(admission, headers: host)), 401)
        XCTAssertEqual(status(decision(admission, path: "/mcp", headers: host)), 401)
        XCTAssertEqual(status(decision(admission, method: "GET", path: "/profiles", headers: host)), 401)
        XCTAssertEqual(decision(admission, method: "GET", path: "/health?probe=1", headers: host), .allow)
        XCTAssertEqual(status(decision(admission, method: "POST", path: "/health", headers: host)), 401)

        let wrong = host.merging(["authorization": "Bearer s3cre"]) { $1 }
        XCTAssertEqual(status(decision(admission, headers: wrong)), 401)
        let basic = host.merging(["authorization": "Basic s3cret"]) { $1 }
        XCTAssertEqual(status(decision(admission, headers: basic)), 401)
        let right = host.merging(["authorization": "bearer   s3cret"]) { $1 }
        XCTAssertEqual(decision(admission, headers: right), .allow)
    }


    func testOriginIsRefusedEvenWithAValidToken() {
        let admission = RequestAdmission(listenHost: "127.0.0.1", authToken: "s3cret")
        let result = decision(admission, headers: [
            "host": "127.0.0.1:7846", "origin": "https://evil.example", "authorization": "Bearer s3cret",
        ])
        XCTAssertEqual(status(result), 403)
    }

    // MARK: - Helpers

    func testLoopbackDetectionAndListParsing() {
        XCTAssertTrue(RequestAdmission(listenHost: "127.0.0.1").isLoopbackOnly)
        XCTAssertTrue(RequestAdmission(listenHost: "localhost").isLoopbackOnly)
        XCTAssertTrue(RequestAdmission(listenHost: "[::1]").isLoopbackOnly)
        XCTAssertFalse(RequestAdmission(listenHost: "0.0.0.0").isLoopbackOnly)
        XCTAssertFalse(RequestAdmission(listenHost: "100.64.0.7").isLoopbackOnly)
        XCTAssertEqual(RequestAdmission.parseList(" a.example , ,b.example,"), ["a.example", "b.example"])
        XCTAssertEqual(RequestAdmission.parseList(nil), [])
    }
}
