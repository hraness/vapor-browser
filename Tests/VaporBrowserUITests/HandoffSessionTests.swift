import AppKit
import VaporBrowserCore
import XCTest
@testable import VaporBrowserUI

/// Visible to AppKit while remaining offscreen and unable to take keyboard focus.
@MainActor
final class HandoffTestWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func showOffscreen() {
        // AppKit normalizes the constructor's origin before first ordering.
        // Set it explicitly while hidden, and retain it across later ordering.
        setFrameOrigin(NSPoint(x: -12000, y: -12000))
        orderBack(nil)
        setFrameOrigin(NSPoint(x: -12000, y: -12000))
    }
}

final class HandoffSessionTests: XCTestCase {
    @MainActor
    private func fixture() -> (HandoffTestWindow, HandoffFooterView, HandoffSession) {
        _ = NSApplication.shared
        NSApplication.shared.finishLaunching()
        let window = HandoffTestWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 560, height: 388),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 388))
        let footer = HandoffFooterView(profile: "fixture", initialMessage: "Review this page.")
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        let session = HandoffSession(window: window, footer: footer) { status in
            HandoffResult(status: status, tabId: "tab_fixture", url: "https://example.invalid/account", title: "Authenticated page")
        }
        session.begin()
        window.showOffscreen()
        return (window, footer, session)
    }

    @MainActor
    private func button(_ title: String, in view: NSView) throws -> NSButton {
        func all(_ view: NSView) -> [NSButton] {
            view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? all($0) }
        }
        return try XCTUnwrap(all(view).first { $0.title == title })
    }

    @MainActor
    private func registered(_ count: Int, in session: HandoffSession) async {
        for _ in 0..<1000 {
            if session.pendingWaiterCount == count { break }
            await Task.yield()
        }
        XCTAssertEqual(session.pendingWaiterCount, count)
    }

    @MainActor
    private func key(_ value: String, code: UInt16, modifiers: NSEvent.ModifierFlags, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: value, charactersIgnoringModifiers: value,
                                      isARepeat: false, keyCode: code))
    }

    @MainActor
    func testReturnResolvesEveryWaiterAndKeepsTheActualWindow() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThan(window.frame.maxX, 0)
        let page = window.contentView
        let first = Task { await session.waitForCompletion() }
        let second = Task { await session.waitForCompletion() }
        await registered(2, in: session)
        let primary = try button("Return to agent", in: footer)
        XCTAssertTrue(primary.performKeyEquivalent(with: try key("\r", code: 36, modifiers: [.command], window: window)))
        let a = await first.value
        let b = await second.value
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.status, "done")
        XCTAssertEqual(a.tabId, "tab_fixture")
        XCTAssertEqual(a.url, "https://example.invalid/account")
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.contentView === page)
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(footer.isHandoffActive)
        XCTAssertFalse(try button("Returned", in: footer).isEnabled)
        XCTAssertEqual(session.pendingWaiterCount, 0)
    }

    @MainActor
    func testCompletionBeforeRegistrationIsCachedAndHideCannotRewriteDone() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        try button("Return to agent", in: footer).performClick(nil)
        let completed = await session.waitForCompletion()
        XCTAssertEqual(completed.status, "done")
        XCTAssertTrue(window.isVisible)
        let returned = try button("Returned", in: footer)
        returned.performClick(nil)
        XCTAssertFalse(returned.performKeyEquivalent(with: try key("\r", code: 36, modifiers: [.command], window: window)))
        XCTAssertEqual(session.result, completed)
        let hide = try button("Hide", in: footer)
        XCTAssertTrue(hide.performKeyEquivalent(with: try key("\u{1b}", code: 53, modifiers: [], window: window)))
        XCTAssertFalse(window.isVisible)
        let late = await session.waitForCompletion()
        XCTAssertEqual(late, completed)
    }

    @MainActor
    func testCancelAndNativeCloseHideAndPreserveCancelledAcrossRegistrationRaces() async throws {
        let (window, footer, session) = fixture()
        defer { session.tearDown(); window.close() }
        let waiter = Task { await session.waitForCompletion() }
        await registered(1, in: session)
        let cancel = try button("Cancel", in: footer)
        XCTAssertTrue(cancel.performKeyEquivalent(with: try key("\u{1b}", code: 53, modifiers: [], window: window)))
        let cancelled = await waiter.value
        XCTAssertEqual(cancelled.status, "cancelled")
        XCTAssertFalse(window.isVisible)

        session.begin(message: "Try again")
        window.showOffscreen()
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(try button("Return to agent", in: footer).isEnabled)
        window.performClose(nil)
        let closedBeforeWait = await session.waitForCompletion()
        XCTAssertEqual(closedBeforeWait.status, "cancelled")
        XCTAssertFalse(window.isVisible)
        XCTAssertNotNil(window.contentView, "Closing a handoff must preserve the page/session")
    }

    @MainActor
    func testTeardownReleasesPendingWaitersAndCannotBeginAnotherHandoff() async throws {
        let (window, footer, session) = fixture()
        defer { window.close() }
        let waiter = Task { await session.waitForCompletion() }
        await registered(1, in: session)
        session.tearDown()
        let result = await waiter.value
        XCTAssertEqual(result.status, "cancelled")
        XCTAssertFalse(session.isActive)
        session.begin()
        XCTAssertFalse(session.isActive)
        XCTAssertNil(footer.onDone)
        XCTAssertNil(footer.onCancel)
        XCTAssertNil(footer.onHide)
    }
}
