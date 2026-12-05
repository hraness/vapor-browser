import Foundation
import VaporBrowserCore
import XCTest

final class HTTPRequestHeadTests: XCTestCase {
    private func parse(_ text: String) -> HTTPRequestHead.ParseResult {
        HTTPRequestHead.parse(Data(text.utf8))
    }

    private func status(_ result: HTTPRequestHead.ParseResult) -> Int? {
        if case .invalid(let status, _, _) = result { return status }
        return nil
    }

    func testParsesAnOrdinaryRequestAndLocatesTheBody() throws {
        let text = "POST /rpc?x=1 HTTP/1.1\r\nHost: 127.0.0.1:7846\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        guard case .head(let head) = parse(text) else { return XCTFail("expected a head") }
        XCTAssertEqual(head.method, "POST")
        XCTAssertEqual(head.path, "/rpc?x=1")
        XCTAssertEqual(head.headers["host"], "127.0.0.1:7846")
        XCTAssertEqual(head.headers["content-type"], "application/json")
        XCTAssertEqual(String(decoding: Data(text.utf8).dropFirst(head.bodyOffset), as: UTF8.self), "{}")
    }

    func testHeadIsDecidedBeforeTheBodyArrives() {
        let text = "POST /rpc HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: https://evil.example\r\nContent-Length: 30000000\r\n\r\n"
        guard case .head(let head) = parse(text) else { return XCTFail("expected a head with no body yet") }
        XCTAssertEqual(head.headers["origin"], "https://evil.example")
    }

    func testIncompleteUntilTheBlankLine() {
        XCTAssertEqual(parse("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n"), .incomplete)
        XCTAssertEqual(parse(""), .incomplete)
    }

    func testDuplicateDecisionHeadersAreRefused() {
        for name in ["Host", "Origin", "Authorization", "Content-Length", "Transfer-Encoding", "Sec-Fetch-Site"] {
            let text = "POST /rpc HTTP/1.1\r\nHost: 127.0.0.1\r\n\(name): a\r\n\(name.uppercased()): b\r\n\r\n"
            let expectDuplicate = name == "Host" ? "Host: 127.0.0.1 then \(name)" : name
            XCTAssertEqual(status(parse(text)), 400, "A second \(expectDuplicate) header must be refused")
        }
        // Ordinary headers may repeat.
        guard case .head = parse("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nAccept: a\r\nAccept: b\r\n\r\n") else {
            return XCTFail("repeated Accept must parse")
        }
    }

    func testBareLineBreaksCannotHideAHeader() {
        XCTAssertEqual(status(parse("POST /rpc HTTP/1.1\r\nHost: 127.0.0.1\r\nX-A: b\nOrigin: https://evil.example\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("POST /rpc HTTP/1.1\r\nHost: 127.0.0.1\r\nX-A: b\rOrigin: https://evil.example\r\n\r\n")), 400)
    }

    func testMalformedLinesAreRefused() {
        XCTAssertEqual(status(parse("\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET http://evil.example/rpc HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET /health SPDY/3\r\nHost: 127.0.0.1\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET /health HTTP/1.1\r\nHost : 127.0.0.1\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n folded\r\n\r\n")), 400)
        XCTAssertEqual(status(parse("GET /health HTTP/1.1\r\nno-colon-here\r\n\r\n")), 400)
    }

    func testOversizedHeadersAreRefusedWithoutWaitingForTheEnd() {
        let endless = "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Pad: " + String(repeating: "a", count: HTTPRequestHead.maxHeaderBytes)
        XCTAssertEqual(status(parse(endless)), 431)
        XCTAssertEqual(status(parse(endless + "\r\n\r\n")), 431)
    }
}
