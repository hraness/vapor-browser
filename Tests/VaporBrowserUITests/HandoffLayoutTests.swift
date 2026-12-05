import AppKit
import WebKit
import XCTest
import VaporBrowserCore
@testable import VaporBrowserUI

final class HandoffLayoutTests: XCTestCase {
    @MainActor
    func testVerificationPageAndHandoffControlsRemainUsable() throws {
        _ = NSApplication.shared
        NSApplication.shared.finishLaunching()
        let window = HandoffTestWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 650),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: .zero, configuration: config)
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "fixture",
            initialMessage: "Complete verification above, then choose Return to agent.",
            initialURL: URL(string: "https://example.invalid/verify")
        )
        let session = HandoffSession(window: window, footer: footer) { [weak page] status in
            HandoffResult(status: status, tabId: "tab_fixture", url: page?.url?.absoluteString ?? "", title: page?.title ?? "")
        }
        defer { session.tearDown(); window.close() }
        session.begin(message: "Complete verification above, then choose Return to agent.")
        window.showOffscreen()
        window.contentView?.layoutSubtreeIfNeeded()
        page.loadHTMLString("""
        <!doctype html><html><meta name="viewport" content="width=device-width">
        <style>body{margin:0;background:#f4f3ef;color:#222;font:16px -apple-system}
        main{margin:60px auto;padding:30px;max-width:420px}h1{font-size:28px}
        input,button{font:inherit;padding:12px;border:1px solid #999;border-radius:6px}
        button{background:#263943;color:white;cursor:pointer}p{line-height:1.6}
        </style><main><p>Vapor Browser · verification preview</p><h1>Verify your sign-in</h1>
        <p>The webpage stays visible above the handoff controls.</p>
        <form onsubmit="event.preventDefault();document.querySelector('#result').textContent='Verification complete'">
        <label>Confirmation code<br><input id="code" value="123456" size="10"></label>
        <button type="submit">Verify</button></form><p id="result">Waiting for your confirmation</p></main></html>
        """, baseURL: nil)
        let deadline = Date().addingTimeInterval(5)
        while page.isLoading && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertFalse(page.isLoading)
        let initialText = try evaluate("document.querySelector('h1').textContent", page: page) as? String
        XCTAssertEqual(initialText, "Verify your sign-in")
        try capture(page: page, footer: footer, name: "01-verification-page.png")

        window.setContentSize(NSSize(width: 560, height: 388))
        footer.updateMessage("Complete verification, then choose Return to agent.")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(footer.frame.height, 68, accuracy: 0.5)
        XCTAssertEqual(page.frame.height, 320, accuracy: 0.5)
        _ = try evaluate("document.querySelector('button').click()", page: page)
        let result = try evaluate("document.querySelector('#result').textContent", page: page) as? String
        XCTAssertEqual(result, "Verification complete")
        try capture(page: page, footer: footer, name: "02-small-window-verified.png")

        let done = try XCTUnwrap(buttons(in: footer).first { $0.title == "Return to agent" })
        let cancel = try XCTUnwrap(buttons(in: footer).first { $0.title == "Cancel" })
        for button in [done, cancel] {
            let frame = button.convert(button.bounds, to: footer)
            XCTAssertTrue(footer.bounds.contains(frame), "Handoff actions must fit inside the footer")
        }
        done.performClick(nil)
        let completed = try XCTUnwrap(session.result)
        XCTAssertEqual(completed.status, "done")
        XCTAssertTrue(window.isVisible, "Returning control must leave the same page window open")
        XCTAssertFalse(footer.isHandoffActive)
        XCTAssertFalse(done.isEnabled)
        XCTAssertEqual(done.title, "Returned")
        XCTAssertEqual(cancel.title, "Hide")
        XCTAssertEqual(try evaluate("document.querySelector('#result').textContent", page: page) as? String, "Verification complete")
        try capture(page: page, footer: footer, name: "03-returned-page-open.png")

        cancel.performClick(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(session.result, completed)
        session.begin(message: "Review the page, or Cancel to return without completing verification.")
        window.showOffscreen()
        cancel.performClick(nil)
        let cancelled = try XCTUnwrap(session.result)
        XCTAssertEqual(cancelled.status, "cancelled")
        XCTAssertFalse(window.isVisible)
        session.begin(message: "The same page is ready for another handoff.")
        window.showOffscreen()
        window.setContentSize(NSSize(width: 900, height: 650))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThan(window.frame.maxX, 0, "Synthetic windows stay offscreen")
        XCTAssertEqual(try evaluate("document.querySelector('#result').textContent", page: page) as? String, "Verification complete")
        try capture(page: page, footer: footer, name: "04-cancel-recovery.png")
    }

    @MainActor
    func testFooterKeepsPageUsableAcrossWindowResizes() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 928),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: .zero, configuration: config)
        let footer = installHandoffContentView(
            in: window, webView: page, profile: "fixture",
            initialMessage: "Complete verification, then choose Return to agent."
        )

        for size in [NSSize(width: 1280, height: 928), NSSize(width: 640, height: 480), NSSize(width: 900, height: 650)] {
            window.setContentSize(size)
            let container = try XCTUnwrap(window.contentView)
            container.layoutSubtreeIfNeeded()
            XCTAssertEqual(footer.frame.height, HandoffFooterView.height, accuracy: 0.5)
            XCTAssertEqual(page.frame.height, size.height - HandoffFooterView.height, accuracy: 0.5)
            XCTAssertEqual(page.frame.minY, footer.frame.maxY, accuracy: 0.5)
            XCTAssertGreaterThan(page.frame.height, size.height * 0.8)
            XCTAssertFalse(container.hasAmbiguousLayout)
            XCTAssertFalse(page.hasAmbiguousLayout)
            XCTAssertFalse(footer.hasAmbiguousLayout)
        }
    }

    @MainActor
    private func buttons(in view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in
            (child as? NSButton).map { [$0] } ?? buttons(in: child)
        }
    }

    @MainActor
    private func capture(page: WKWebView, footer: HandoffFooterView, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["RA_WALK_DIR"] else { return }
        var snapshot: Result<NSImage, Error>?
        page.takeSnapshot(with: nil) { image, error in
            if let error { snapshot = .failure(error) }
            else if let image { snapshot = .success(image) }
        }
        let deadline = Date().addingTimeInterval(5)
        while snapshot == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        let pageImage = try XCTUnwrap(snapshot).get()
        let footerBitmap = try XCTUnwrap(footer.bitmapImageRepForCachingDisplay(in: footer.bounds))
        footer.cacheDisplay(in: footer.bounds, to: footerBitmap)
        let image = NSImage(size: NSSize(width: page.frame.width, height: page.frame.height + footer.frame.height))
        image.lockFocus()
        pageImage.draw(in: NSRect(x: 0, y: footer.frame.height, width: page.frame.width, height: page.frame.height))
        footerBitmap.draw(in: NSRect(origin: .zero, size: footer.frame.size))
        image.unlockFocus()
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name))
    }

    @MainActor
    private func evaluate(_ script: String, page: WKWebView) throws -> Any? {
        var result: Result<Any?, Error>?
        page.evaluateJavaScript(script) { value, error in
            if let error { result = .failure(error) }
            else { result = .success(value) }
        }
        let deadline = Date().addingTimeInterval(5)
        while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return try XCTUnwrap(result).get()
    }
}
