import Foundation
import VaporBrowserCore
import XCTest

final class DiagnosticsTests: XCTestCase {
    func testRingBufferEvictionAtDefaultCapacity100() {
        var buffer = TabDiagnosticBuffer()
        XCTAssertEqual(buffer.capacity, 100)
        XCTAssertTrue(buffer.entries().isEmpty)
        XCTAssertEqual(buffer.errorCount(), 0)
        XCTAssertNil(buffer.summaryLine())

        for i in 1...125 {
            buffer.append(
                DiagnosticEntry(
                    timestampMs: UInt64(i * 10),
                    kind: .consoleError,
                    message: "err \(i)",
                    url: "https://example.com/\(i)",
                    status: nil
                )
            )
        }

        let entries = buffer.entries()
        XCTAssertEqual(entries.count, 100)
        XCTAssertEqual(entries.first?.message, "err 26")
        XCTAssertEqual(entries.last?.message, "err 125")
        XCTAssertEqual(buffer.errorCount(), 100)
    }

    func testClearResetsBufferAndSummaryLine() {
        var buffer = TabDiagnosticBuffer(capacity: 10)
        buffer.append(DiagnosticEntry(timestampMs: 1, kind: .consoleError, message: "boom"))
        buffer.append(DiagnosticEntry(timestampMs: 2, kind: .networkError, message: "HTTP 500", url: "https://api.example.com", status: 500))

        XCTAssertEqual(buffer.entries().count, 2)
        XCTAssertEqual(buffer.errorCount(), 2)
        XCTAssertNotNil(buffer.summaryLine())

        buffer.clear()
        XCTAssertTrue(buffer.entries().isEmpty)
        XCTAssertEqual(buffer.errorCount(), 0)
        XCTAssertNil(buffer.summaryLine())
    }

    func testSummaryLineExactCounts() {
        var buffer = TabDiagnosticBuffer()
        XCTAssertNil(buffer.summaryLine())

        buffer.append(DiagnosticEntry(timestampMs: 1, kind: .consoleError, message: "e1"))
        buffer.append(DiagnosticEntry(timestampMs: 2, kind: .consoleError, message: "e2"))
        buffer.append(DiagnosticEntry(timestampMs: 3, kind: .networkError, message: "HTTP 404", url: "https://example.com/missing", status: 404))
        XCTAssertEqual(buffer.summaryLine(), "! 2 console errors · 1 failed request")
        XCTAssertEqual(buffer.errorCount(), 3)

        buffer.append(DiagnosticEntry(timestampMs: 4, kind: .pageError, message: "ReferenceError"))
        buffer.append(DiagnosticEntry(timestampMs: 5, kind: .consoleWarn, message: "deprecated"))
        buffer.append(DiagnosticEntry(timestampMs: 6, kind: .consoleWarn, message: "deprecated 2"))
        buffer.append(DiagnosticEntry(timestampMs: 7, kind: .dialog, message: "alert: ok"))

        XCTAssertEqual(
            buffer.summaryLine(),
            "! 2 console errors · 1 page error · 1 failed request · 2 console warnings · 1 dialog"
        )
        // Warnings and dialogs are not counted in errorCount().
        XCTAssertEqual(buffer.errorCount(), 4)
    }

    func testDiagnosticEntryCodableRoundTrip() throws {
        let entry = DiagnosticEntry(
            timestampMs: 1_700_000_000_000,
            kind: .networkError,
            message: "HTTP 503",
            url: "https://example.com/api",
            status: 503
        )
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(DiagnosticEntry.self, from: data)
        XCTAssertEqual(decoded, entry)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"network_error\""))
    }

    func testDiagnosticsUserScriptJSSanity() {
        XCTAssertTrue(diagnosticsUserScriptJS.contains("__vaporDiagInstalled"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("console.error"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("console.warn"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("addEventListener('error'"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("addEventListener('unhandledrejection'"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("window.fetch"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("XMLHttpRequest"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("vaporDiag"))
        XCTAssertTrue(diagnosticsUserScriptJS.contains("postMessage"))
    }
}
