import AppKit
import VaporBrowserCore

/// Owns one window's human handoff, including late waiters and native close actions.
@MainActor
public final class HandoffSession: NSObject, NSWindowDelegate {
    public private(set) var isActive = true
    public private(set) var result: HandoffResult?
    public var onWindowHidden: (() -> Void)?

    private let window: NSWindow
    private let footer: HandoffFooterView
    private let snapshot: (String) -> HandoffResult
    private var waiters: [CheckedContinuation<HandoffResult, Never>] = []
    private var isTornDown = false
    var pendingWaiterCount: Int { waiters.count }

    public init(window: NSWindow, footer: HandoffFooterView, snapshot: @escaping (String) -> HandoffResult) {
        self.window = window
        self.footer = footer
        self.snapshot = snapshot
        super.init()
        window.delegate = self
        footer.onDone = { [weak self] in self?.returnToAgent() }
        footer.onCancel = { [weak self] in self?.cancelAndHide() }
        footer.onHide = { [weak self] in self?.cancelAndHide() }
    }

    /// Explicitly showing a completed window starts a fresh handoff. Updating
    /// an active handoff keeps its existing waiters attached to the same result.
    public func begin(message: String? = nil) {
        guard !isTornDown else { return }
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isActive {
            result = nil
            isActive = true
            footer.beginHandoff(message: trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? HandoffDefaults.showMessage)
        } else if let trimmed, !trimmed.isEmpty {
            footer.updateMessage(trimmed)
        }
    }

    public func waitForCompletion() async -> HandoffResult {
        if let result { return result }
        guard isActive else { return snapshot("cancelled") }
        return await withCheckedContinuation { waiters.append($0) }
    }

    public func returnToAgent() {
        complete(status: "done")
    }

    public func cancelAndHide() {
        complete(status: "cancelled")
        let wasVisible = window.isVisible
        window.orderOut(nil)
        if wasVisible { onWindowHidden?() }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelAndHide()
        return false
    }

    public func tearDown() {
        complete(status: "cancelled")
        isTornDown = true
        footer.onDone = nil
        footer.onCancel = nil
        footer.onHide = nil
        window.delegate = nil
        onWindowHidden = nil
    }

    private func complete(status: String) {
        guard isActive else { return }
        let completed = snapshot(status)
        result = completed
        isActive = false
        footer.finishHandoff(status: status)
        let pending = waiters
        waiters.removeAll()
        for continuation in pending { continuation.resume(returning: completed) }
    }
}
