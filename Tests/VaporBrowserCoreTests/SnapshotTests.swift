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
        XCTAssertTrue(snapshotExtractionJS.contains("totalElementCount"))
    }

    func testScopedSnapshotExtractionJSAndEscaping() {
        let selector = "main[data-pane=\"login's\"]"
        let js = snapshotExtractionJS(selector: selector, maxElements: 42)
        XCTAssertTrue(js.contains("const scopeSelector = \(jsStringLiteral(selector));"))
        XCTAssertTrue(js.contains("const maxElements = 42;"))
        XCTAssertTrue(js.contains("document.querySelector(scopeSelector)"))
        XCTAssertTrue(js.contains("totalElementCount"))
    }

    func testFormatCompactTreeTruncationFooterAndDiagnosticSummary() {
        let snapshot = PageSnapshot(
            tabId: "tab_2",
            profile: "default",
            url: "https://example.com/big",
            title: "Big Page",
            epoch: 5,
            elements: [
                SnapshotElement(ref: "@e1", role: "button", name: "Submit", selector: "#submit", tag: "button"),
            ],
            textPreview: "Lots of items",
            totalElementCount: 25,
            diagnosticSummary: "! 2 console errors · 1 failed request"
        )

        let tree = formatCompactTree(snapshot)
        let lines = tree.components(separatedBy: "\n")

        XCTAssertEqual(lines[0], "[tab_2 | profile: default | epoch: 5] Big Page — https://example.com/big")
        XCTAssertEqual(lines[1], "@e1 [button] \"Submit\"")
        XCTAssertEqual(lines[2], "... 24 more elements (use --selector or --max-elements)")
        XCTAssertEqual(lines[3], "")
        XCTAssertEqual(lines[4], "Text preview: Lots of items")
        XCTAssertEqual(lines[5], "! 2 console errors · 1 failed request")
    }

    func testClickXYJSAndPressKeyJSAndWaitConditionJS() {
        let xyJS = clickXYJS(x: 123.5, y: 456.25)
        XCTAssertTrue(xyJS.contains("const x = 123.5;"))
        XCTAssertTrue(xyJS.contains("const y = 456.25;"))
        XCTAssertTrue(xyJS.contains("document.elementFromPoint(x, y)"))
        XCTAssertTrue(xyJS.contains("mousedown"))
        XCTAssertTrue(xyJS.contains("click"))

        let keyJS = pressKeyJS(key: "Escape\" + alert(1)")
        XCTAssertTrue(keyJS.contains("const key = \(jsStringLiteral("Escape\" + alert(1)"));"))
        XCTAssertTrue(keyJS.contains("keydown"))
        XCTAssertTrue(keyJS.contains("keyup"))
        XCTAssertTrue(keyJS.contains("dialog[open]"))

        let waitJS = waitConditionJS(selector: ".ready[data-x='1']", text: "Welcome \"user\"")
        XCTAssertTrue(waitJS.contains("const sel = \(jsStringLiteral(".ready[data-x='1']"));"))
        XCTAssertTrue(waitJS.contains("const txt = \(jsStringLiteral("Welcome \"user\""));"))
        XCTAssertTrue(waitJS.contains("document.querySelector(sel)"))
        XCTAssertTrue(waitJS.contains("bodyText.includes(txt)"))

        let waitOnlyText = waitConditionJS(selector: nil, text: "Done")
        XCTAssertTrue(waitOnlyText.contains("const sel = null;"))
        XCTAssertTrue(waitOnlyText.contains("const txt = \"Done\";"))
    }

    func testAnnotateOverlayJSAndSkillDocument() {
        XCTAssertTrue(annotateOverlayJS.contains("__vapor_annotate_overlay__"))
        XCTAssertTrue(annotateOverlayJS.contains("pointer-events:none"))
        XCTAssertTrue(annotateOverlayJS.contains("#e85d2a"))
        XCTAssertTrue(annotateOverlayJS.contains("[data-vapor-ref]"))
        XCTAssertTrue(removeAnnotateOverlayJS.contains("__vapor_annotate_overlay__"))

        XCTAssertTrue(VaporSkillDocument.markdown.contains("vapor-browser"))
        XCTAssertTrue(VaporSkillDocument.markdown.contains("snapshot"))
        XCTAssertTrue(VaporSkillDocument.markdown.contains("logs"))
    }
}
