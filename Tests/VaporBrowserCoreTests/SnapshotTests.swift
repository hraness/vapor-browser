import Foundation
import VaporBrowserCore
import XCTest

final class SnapshotTests: XCTestCase {
    func testFormatCompactTree() {
        let snapshot = PageSnapshot(
            tabId: "tab_1",
            profile: "default",
            url: "https://example.com/login",
            title: "Sign In",
            epoch: 3,
            elements: [
                SnapshotElement(
                    ref: "@e1",
                    role: "button",
                    name: "Sign in",
                    selector: "#signin",
                    tag: "button"
                ),
                SnapshotElement(
                    ref: "@e2",
                    role: "textbox",
                    name: "Email",
                    selector: "input[name=\"email\"]",
                    tag: "input",
                    value: ""
                ),
                SnapshotElement(
                    ref: "@e3",
                    role: "button",
                    name: "Continue",
                    selector: "button",
                    tag: "button",
                    disabled: true
                ),
            ],
            textPreview: "Welcome back\nPlease sign in."
        )

        let tree = formatCompactTree(snapshot)
        let lines = tree.components(separatedBy: "\n")

        XCTAssertEqual(lines[0], "[tab_1 | profile: default | epoch: 3] Sign In — https://example.com/login")
        XCTAssertEqual(lines[1], "@e1 [button] \"Sign in\"")
        XCTAssertEqual(lines[2], "@e2 [textbox] \"Email\" value=\"\"")
        XCTAssertEqual(lines[3], "@e3 [button] \"Continue\" [disabled]")
        XCTAssertEqual(lines[4], "")
        XCTAssertEqual(lines[5], "Text preview: Welcome back Please sign in.")
    }

    func testSnapshotRefParsing() {
        XCTAssertEqual(SnapshotRef.parse("@e1"), "@e1")
        XCTAssertEqual(SnapshotRef.parse("e42"), "@e42")
        XCTAssertEqual(SnapshotRef.parse("  @E7 \n"), "@e7")

        XCTAssertNil(SnapshotRef.parse(""))
        XCTAssertNil(SnapshotRef.parse("@e0"))
        XCTAssertNil(SnapshotRef.parse("@e-1"))
        XCTAssertNil(SnapshotRef.parse("@e1abc"))
        XCTAssertNil(SnapshotRef.parse("button"))
        XCTAssertNil(SnapshotRef.parse("@e1'; alert(1); //"))
    }

    func testJSStringEscapingPreventsInjection() {
        let malicious = "hello \"world\" 'single' \\ backslash \n newline \r\n crlf </script>\u{2028}\u{2029}; alert(1);"
        let literal = jsStringLiteral(malicious)

        // Must be a valid JSON string literal that decodes back to the exact input
        // (after unescaping U+2028/U+2029 which JSON allows as \u2028/\u2029).
        let decoded = try? JSONDecoder().decode(String.self, from: Data(literal.utf8))
        XCTAssertEqual(decoded, malicious)
        XCTAssertFalse(literal.contains("\n"))
        XCTAssertFalse(literal.contains("\r"))
        XCTAssertFalse(literal.contains("\u{2028}"))
        XCTAssertFalse(literal.contains("\u{2029}"))

        // Verify clickRefJS and typeRefJS embed JSON-encoded literals safely.
        let clickJS = clickRefJS(ref: "@e1\" + alert(1) + \"")
        XCTAssertTrue(clickJS.contains("const ref = \"@e1\\\" + alert(1) + \\\"\";"))

        let typeJS = typeRefJS(ref: "@e2", text: malicious, submit: true)
        XCTAssertTrue(typeJS.contains("const ref = \"@e2\";"))
        XCTAssertTrue(typeJS.contains("const shouldSubmit = true;"))
        XCTAssertTrue(typeJS.contains("const text = \(literal);"))
    }

    func testSnapshotExtractionJSContainsRequiredSelectors() {
        XCTAssertTrue(snapshotExtractionJS.contains("data-vapor-ref"))
        XCTAssertTrue(snapshotExtractionJS.contains("[role=\"button\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("[role=\"link\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("[role=\"textbox\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("[role=\"tab\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("[role=\"menuitem\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("[contenteditable=\"true\"]"))
        XCTAssertTrue(snapshotExtractionJS.contains("JSON.stringify"))
    }
}
