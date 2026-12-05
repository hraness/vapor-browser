import AppKit
import Foundation
import VaporBrowserCore
import VaporBrowserUI
import WebKit

/// Errors raised by the live macOS `WKWebView` engine.
public enum WebKitEngineError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case navigationFailed(String)
    case navigationTimedOut(String)
    case invalidSnapshotPayload(String)
    case jsActionFailed(String)
    case screenshotEncodingFailed
    case noOpenTabs
    case tabCapReached(maxTabs: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid URL: '\(url)'"
        case .navigationFailed(let reason):
            return "Navigation failed: \(reason)"
        case .navigationTimedOut(let url):
            return "Navigation timed out while loading '\(url)'"
        case .invalidSnapshotPayload(let detail):
            return "Invalid snapshot payload from WebKit: \(detail)"
        case .jsActionFailed(let detail):
            return "Browser action failed: \(detail)"
        case .screenshotEncodingFailed:
            return "Failed to encode WebKit snapshot image as PNG."
        case .noOpenTabs:
            return "No open browser tabs available."
        case .tabCapReached(let maxTabs):
            return "Tab limit reached (\(maxTabs)); all open tabs are currently visible or busy. Close a tab or increase --max-tabs."
        }
    }
}

/// Per-tab WebKit navigation and UI delegate that coordinates async load completion
/// and auto-dismisses JavaScript dialogs so background tabs never hang.
@MainActor
final class TabNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var isLoading = false
    var onDiagnostic: ((DiagnosticEntry) -> Void)?
    var onURLChange: ((URL?) -> Void)?

    func beginNavigation() {
        isLoading = true
    }

    func waitForLoad(urlDescription: String, timeoutSeconds: Double = 20.0) async throws {
        if !isLoading {
            return
        }
        let waiterId = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            waiters[waiterId] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self else { return }
                if let pending = self.waiters.removeValue(forKey: waiterId) {
                    self.isLoading = false
                    pending.resume(throwing: WebKitEngineError.navigationTimedOut(urlDescription))
                }
            }
        }
    }

    func cancelAll(error: Error) {
        isLoading = false
        let current = waiters
        waiters.removeAll()
        for (_, cont) in current {
            cont.resume(throwing: error)
        }
    }

    private func completeAll(with result: Result<Void, Error>) {
        isLoading = false
        let current = waiters
        waiters.removeAll()
        for (_, cont) in current {
            switch result {
            case .success:
                cont.resume()
            case .failure(let err):
                cont.resume(throwing: err)
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onURLChange?(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onURLChange?(webView.url)
        completeAll(with: .success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        completeAll(with: .failure(WebKitEngineError.navigationFailed(error.localizedDescription)))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        completeAll(with: .failure(WebKitEngineError.navigationFailed(error.localizedDescription)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        completeAll(with: .failure(WebKitEngineError.navigationFailed("WebKit content process terminated.")))
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Keep target="_blank" navigations inside the same tab so agent refs remain in one handle.
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        recordDialog(kind: "alert", message: message, frame: frame, webView: webView)
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        recordDialog(kind: "confirm", message: message, frame: frame, webView: webView)
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        recordDialog(kind: "prompt", message: prompt, frame: frame, webView: webView)
        completionHandler(nil)
    }

    private func recordDialog(kind: String, message: String, frame: WKFrameInfo, webView: WKWebView) {
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let url = frame.request.url?.absoluteString ?? webView.url?.absoluteString
        let entry = DiagnosticEntry(
            timestampMs: nowMs,
            kind: .dialog,
            message: "\(kind): \(message)",
            url: url
        )
        onDiagnostic?(entry)
    }
}

/// Weakly-scoped `WKScriptMessageHandler` forwarding passive page diagnostics from
/// `window.webkit.messageHandlers.vaporDiag` into a tab's `TabDiagnosticBuffer` without retain cycles.
@MainActor
private final class TabDiagnosticsMessageHandler: NSObject, WKScriptMessageHandler {
    static let handlerName = "vaporDiag"
    weak var owner: TabHandle?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.handlerName,
              let dict = message.body as? [String: Any],
              let kindRaw = dict["kind"] as? String,
              let kind = DiagnosticKind(rawValue: kindRaw),
              let msg = dict["message"] as? String
        else {
            return
        }
        let url = dict["url"] as? String
        let status: Int? = (dict["status"] as? NSNumber)?.intValue
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let entry = DiagnosticEntry(
            timestampMs: nowMs,
            kind: kind,
            message: msg,
            url: url,
            status: status
        )
        owner?.diagnostics.append(entry)
    }
}

/// Intercepts the native window close button so closing a tab window hides it
/// cleanly without destroying the tab's session or cookies.
@MainActor
private final class TabWindowDelegate: NSObject, NSWindowDelegate {
    var onShouldClose: (() -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onShouldClose?()
        return false
    }
}

/// Live WebKit tab container pairing a `WKWebView` with an offscreen/hidden `NSWindow`.
@MainActor
final class TabHandle {
    let tabId: String
    let profile: String
    let window: NSWindow
    let webView: WKWebView
    let footerView: HandoffFooterView
    let delegate: TabNavigationDelegate
    var diagnostics = TabDiagnosticBuffer(capacity: 100)
    var lastActiveAtMs: UInt64
    var inFlightCount: Int = 0
    var onWindowHidden: (() -> Void)?
    private let diagnosticsHandler: TabDiagnosticsMessageHandler
    private let windowDelegate: TabWindowDelegate
    private var handoffWaiters: [CheckedContinuation<HandoffResult, Never>] = []

    init(tabId: String, profile: String, dataStore: WKWebsiteDataStore, lastActiveAtMs: UInt64) {
        self.tabId = tabId
        self.profile = profile
        self.lastActiveAtMs = lastActiveAtMs

        let rect = NSRect(x: 0, y: 0, width: 1280, height: 860 + Int(HandoffFooterView.height))
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Vapor Browser — \(profile) [\(tabId)]"
        window.isReleasedWhenClosed = false
        window.center()

        let userContentController = WKUserContentController()
        let diagScript = WKUserScript(
            source: diagnosticsUserScriptJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(diagScript)

        let diagHandler = TabDiagnosticsMessageHandler()
        userContentController.add(diagHandler, name: TabDiagnosticsMessageHandler.handlerName)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.userContentController = userContentController
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: rect, configuration: config)

        let delegate = TabNavigationDelegate()
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate

        let footerView = installHandoffContentView(
            in: window,
            webView: webView,
            profile: profile,
            initialMessage: HandoffDefaults.showMessage
        )

        let windowDelegate = TabWindowDelegate()
        window.delegate = windowDelegate

        self.window = window
        self.webView = webView
        self.footerView = footerView
        self.delegate = delegate
        self.diagnosticsHandler = diagHandler
        self.windowDelegate = windowDelegate

        diagHandler.owner = self
        delegate.onDiagnostic = { [weak self] entry in
            self?.diagnostics.append(entry)
        }
        delegate.onURLChange = { [weak self] url in
            self?.footerView.updateLocation(url: url)
        }
        footerView.onDone = { [weak self] in
            self?.completeHandoff(status: "done", hideWindow: true)
        }
        footerView.onCancel = { [weak self] in
            self?.completeHandoff(status: "cancelled", hideWindow: true)
        }
        windowDelegate.onShouldClose = { [weak self] in
            self?.completeHandoff(status: "cancelled", hideWindow: true)
        }
    }

    func waitForHandoff() async -> HandoffResult {
        await withCheckedContinuation { continuation in
            handoffWaiters.append(continuation)
        }
    }

    func completeHandoff(status: String, hideWindow: Bool) {
        let currentURL = webView.url?.absoluteString ?? ""
        let currentTitle = webView.title ?? ""
        let result = HandoffResult(
            status: status,
            tabId: tabId,
            url: currentURL,
            title: currentTitle
        )
        let pending = handoffWaiters
        handoffWaiters.removeAll()
        if hideWindow {
            window.orderOut(nil)
            onWindowHidden?()
        }
        for continuation in pending {
            continuation.resume(returning: result)
        }
    }

    func tearDown() {
        completeHandoff(status: "cancelled", hideWindow: false)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TabDiagnosticsMessageHandler.handlerName
        )
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        window.delegate = nil
        delegate.onDiagnostic = nil
        delegate.onURLChange = nil
        footerView.onDone = nil
        footerView.onCancel = nil
        windowDelegate.onShouldClose = nil
        onWindowHidden = nil
        diagnosticsHandler.owner = nil
    }
}

private struct JSActionResponse: Decodable {
    let ok: Bool
    let error: String?
    let ref: String?
    let tag: String?
}

private final class EngineMonitorHolder: @unchecked Sendable {
    var reaperTask: Task<Void, Never>?
    var memoryPressureSource: DispatchSourceMemoryPressure?

    func stop() {
        reaperTask?.cancel()
        reaperTask = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
    }

    deinit {
        stop()
    }
}

/// Real macOS `WKWebView` implementation of `BrowserEngine`.
///
/// - Uses `WKWebsiteDataStore(forIdentifier: StoreId.uuid(for: profile))` so every profile
///   has an isolated, persistent cookie & storage container matching `vapor-plugin-claude-reset`.
/// - Enforces all formal invariants (`ProfileIsolation`, `MonotonicSnapshotEpoch`,
///   `NoStaleRefAction`, `TabLifecycleConservation`) via `BrowserSessionLedger`.
/// - Keeps windows hidden/offscreen by default so agents never steal focus unless
///   `showWindow(tabId:visible:true)` is explicitly requested.
@MainActor
public final class WebKitEngine: BrowserEngine {
    private var ledger = BrowserSessionLedger(recordTrace: false)
    private var tabs: [String: TabHandle] = [:]
    private var tabOrder: [String] = []
    private var dataStores: [String: WKWebsiteDataStore] = [:]
    private var knownProfiles: Set<String> = [StoreId.defaultProfile]
    private let reaperPolicy: TabReaperPolicy
    private let profileIndex: ProfileIndexStore
    private let monitors = EngineMonitorHolder()

    public init(
        reaperPolicy: TabReaperPolicy = TabReaperPolicy(),
        profileIndex: ProfileIndexStore = ProfileIndexStore(fileURL: ProfileIndexStore.defaultFileURL())
    ) {
        self.reaperPolicy = reaperPolicy
        self.profileIndex = profileIndex
    }

    // MARK: - Background Lifecycle Monitors

    /// Starts the periodic idle tab reaper (ticks every 60s when `reaperPolicy.idleTTLMs > 0`).
    public func startReaper() {
        monitors.reaperTask?.cancel()
        monitors.reaperTask = nil

        guard reaperPolicy.idleTTLMs > 0 else { return }

        monitors.reaperTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { break }
                let victims = self.reaperPolicy.selectIdleTabsToReap(
                    tabs: self.currentActivitySnapshots(),
                    nowMs: Self.nowMs()
                )
                for tabId in victims {
                    guard let h = self.tabs[tabId], !h.window.isVisible, h.inFlightCount == 0 else { continue }
                    logStderr("Reaping idle tab '\(tabId)' (idleTTLMs=\(self.reaperPolicy.idleTTLMs))")
                    _ = try? self.closeTabSync(tabId: tabId)
                }
            }
        }
    }

    /// Starts the macOS memory-pressure listener to reclaim hidden non-busy tabs under pressure.
    public func startMemoryPressureMonitor() {
        monitors.memoryPressureSource?.cancel()
        monitors.memoryPressureSource = nil

        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let isCritical = source.data.contains(.critical)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let victims = self.reaperPolicy.selectMemoryPressureTabsToReap(
                    tabs: self.currentActivitySnapshots(),
                    nowMs: Self.nowMs(),
                    critical: isCritical
                )
                for tabId in victims {
                    guard let h = self.tabs[tabId], !h.window.isVisible, h.inFlightCount == 0 else { continue }
                    logStderr("Reaping tab '\(tabId)' under \(isCritical ? "critical" : "warning") memory pressure")
                    _ = try? self.closeTabSync(tabId: tabId)
                }
            }
        }
        source.resume()
        monitors.memoryPressureSource = source
    }

    /// Cancels any active background reaper task and memory pressure monitor.
    public func stopBackgroundMonitors() {
        monitors.stop()
    }

    // MARK: - BrowserEngine

    public func listTabs(profile: String?) async throws -> [BrowserTabInfo] {
        let records = ledger.listTabs(profile: profile)
        return records.map { record in
            if let handle = tabs[record.tabId] {
                let liveURL = handle.webView.url?.absoluteString
                let liveTitle = handle.webView.title
                return BrowserTabInfo(
                    tabId: record.tabId,
                    profile: record.profile,
                    url: (liveURL?.isEmpty == false) ? liveURL! : record.url,
                    title: (liveTitle?.isEmpty == false) ? liveTitle! : record.title,
                    epoch: record.epoch
                )
            }
            return BrowserTabInfo(record: record)
        }
    }

    public func openTab(url rawURL: String, profile: String?) async throws -> BrowserTabInfo {
        try await openTab(url: rawURL, profile: profile, ephemeral: false)
    }

    public func openTab(url rawURL: String, profile: String?, ephemeral: Bool) async throws -> BrowserTabInfo {
        // 1. Validate URL, mutual exclusivity, and profile name BEFORE evicting any tab.
        let targetURL = try normalizeURL(rawURL)
        let resolvedProfile: String?
        if ephemeral {
            if let profile, !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SessionError.invalidProfile(
                    "Cannot specify both 'profile' ('\(profile)') and 'ephemeral: true'; they are mutually exclusive."
                )
            }
            resolvedProfile = nil
        } else {
            do {
                resolvedProfile = try StoreId.normalizeProfile(profile)
            } catch let err as StoreIdError {
                throw SessionError.invalidProfile(err.localizedDescription)
            }
        }

        // 2. Enforce tab cap via synchronous LRU eviction (no suspension points before inserting new tab).
        while tabs.count >= reaperPolicy.maxTabs {
            guard let victimId = reaperPolicy.selectEvictionCandidate(tabs: currentActivitySnapshots()) else {
                throw WebKitEngineError.tabCapReached(maxTabs: reaperPolicy.maxTabs)
            }
            _ = try closeTabSync(tabId: victimId)
        }

        // 3. Create ledger record and WebKit data store.
        let now = Self.nowMs()
        let record: TabRecord
        let store: WKWebsiteDataStore
        if ephemeral {
            record = try ledger.openTab(profile: nil, url: targetURL.absoluteString, ephemeral: true)
            store = WKWebsiteDataStore.nonPersistent()
        } else {
            let normalizedProfile = resolvedProfile ?? StoreId.defaultProfile
            record = try ledger.openTab(profile: normalizedProfile, url: targetURL.absoluteString, ephemeral: false)
            knownProfiles.insert(record.profile)
            try? profileIndex.record(profile: record.profile, nowMs: now)
            store = dataStore(for: record.profile)
        }

        let handle = TabHandle(
            tabId: record.tabId,
            profile: record.profile,
            dataStore: store,
            lastActiveAtMs: now
        )
        handle.onWindowHidden = { [weak self] in
            self?.updateActivationPolicyIfNoWindowsVisible()
        }
        tabs[record.tabId] = handle
        tabOrder.append(record.tabId)

        return try await withActiveTab(handle) {
            if targetURL.absoluteString != "about:blank" {
                handle.delegate.beginNavigation()
                handle.webView.load(URLRequest(url: targetURL))
                try await handle.delegate.waitForLoad(urlDescription: targetURL.absoluteString)
            }

            let finalURL = handle.webView.url?.absoluteString ?? record.url
            let finalTitle = handle.webView.title ?? record.title
            handle.window.title = makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: finalTitle)

            return BrowserTabInfo(
                tabId: record.tabId,
                profile: record.profile,
                url: finalURL.isEmpty ? record.url : finalURL,
                title: finalTitle,
                epoch: record.epoch
            )
        }
    }

    public func navigate(tabId: String, url rawURL: String) async throws -> BrowserTabInfo {
        let targetURL = try normalizeURL(rawURL)
        let record = try ledger.navigate(tabId: tabId, url: targetURL.absoluteString)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            handle.delegate.beginNavigation()
            handle.webView.load(URLRequest(url: targetURL))
            try await handle.delegate.waitForLoad(urlDescription: targetURL.absoluteString)

            let finalURL = handle.webView.url?.absoluteString ?? record.url
            let finalTitle = handle.webView.title ?? record.title
            handle.window.title = makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: finalTitle)

            return BrowserTabInfo(
                tabId: record.tabId,
                profile: record.profile,
                url: finalURL.isEmpty ? record.url : finalURL,
                title: finalTitle,
                epoch: record.epoch
            )
        }
    }

    public func snapshot(tabId: String) async throws -> PageSnapshot {
        try await snapshot(tabId: tabId, selector: nil, maxElements: nil)
    }

    public func snapshot(
        tabId: String,
        selector: String?,
        maxElements: Int?
    ) async throws -> PageSnapshot {
        let existing = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = snapshotExtractionJS(selector: selector, maxElements: maxElements ?? 150)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            guard let jsonString = rawResult as? String else {
                throw WebKitEngineError.invalidSnapshotPayload("Expected JSON string from snapshotExtractionJS")
            }

            let payload: RawSnapshotPayload
            do {
                payload = try JSONDecoder().decode(RawSnapshotPayload.self, from: Data(jsonString.utf8))
            } catch {
                throw WebKitEngineError.invalidSnapshotPayload(error.localizedDescription)
            }

            let resolvedURL = payload.url.isEmpty ? (handle.webView.url?.absoluteString ?? existing.url) : payload.url
            let resolvedTitle = payload.title.isEmpty ? (handle.webView.title ?? existing.title) : payload.title

            let updated = try ledger.recordSnapshot(
                tabId: tabId,
                url: resolvedURL,
                title: resolvedTitle,
                refs: payload.elements.map(\.ref)
            )

            return PageSnapshot(
                tabId: updated.tabId,
                profile: updated.profile,
                url: updated.url,
                title: updated.title,
                epoch: updated.epoch,
                elements: payload.elements,
                textPreview: payload.textPreview,
                totalElementCount: payload.totalElementCount,
                diagnosticSummary: handle.diagnostics.summaryLine()
            )
        }
    }

    public func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        let handle = try requireTabHandle(tabId: tabId)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

        return try await withActiveTab(handle) {
            let script = clickRefJS(ref: canonicalRef)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "click \(canonicalRef)")

            return BrowserActionResult(
                tabId: record.tabId,
                ref: canonicalRef,
                epoch: record.epoch,
                message: "Clicked \(canonicalRef) on \(record.tabId) at epoch \(record.epoch)"
            )
        }
    }

    public func clickXY(tabId: String, x: Double, y: Double) async throws -> String {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = clickXYJS(x: x, y: y)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "click at (\(x), \(y))")

            return "Clicked (\(x), \(y)) on \(tabId)"
        }
    }

    public func type(
        tabId: String,
        ref: String,
        text: String,
        epoch: UInt64,
        submit: Bool
    ) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        let handle = try requireTabHandle(tabId: tabId)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

        return try await withActiveTab(handle) {
            let script = typeRefJS(ref: canonicalRef, text: text, submit: submit)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "type into \(canonicalRef)")

            return BrowserActionResult(
                tabId: record.tabId,
                ref: canonicalRef,
                epoch: record.epoch,
                message: "Typed \(text.count) chars into \(canonicalRef) on \(record.tabId) at epoch \(record.epoch) (submit=\(submit))"
            )
        }
    }

    public func eval(tabId: String, expression: String) async throws -> BrowserEvalResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let rawResult = try await handle.webView.evaluateJavaScript(expression)
            let value = Self.convertToJSONValue(rawResult)
            return BrowserEvalResult(tabId: tabId, value: value)
        }
    }

    public func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        try await screenshot(tabId: tabId, path: path, annotate: false)
    }

    public func screenshot(
        tabId: String,
        path: String?,
        annotate: Bool
    ) async throws -> BrowserScreenshotResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let image: NSImage
            if annotate {
                _ = try await handle.webView.evaluateJavaScript(annotateOverlayJS)
                do {
                    _ = try? await handle.webView.callAsyncJavaScript(
                        "await new Promise(r => { let done = false; const fin = () => { if (!done) { done = true; r(); } }; requestAnimationFrame(() => requestAnimationFrame(fin)); setTimeout(fin, 100); }); return true;",
                        arguments: [:],
                        in: nil,
                        contentWorld: .page
                    )
                    let config = WKSnapshotConfiguration()
                    image = try await handle.webView.takeSnapshot(configuration: config)
                } catch {
                    _ = try? await handle.webView.evaluateJavaScript(removeAnnotateOverlayJS)
                    throw error
                }
                _ = try? await handle.webView.evaluateJavaScript(removeAnnotateOverlayJS)
            } else {
                let config = WKSnapshotConfiguration()
                image = try await handle.webView.takeSnapshot(configuration: config)
            }

            guard let tiffData = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiffData),
                  let pngData = bitmap.representation(using: .png, properties: [:])
            else {
                throw WebKitEngineError.screenshotEncodingFailed
            }

            if let path, !path.isEmpty {
                let fileURL = URL(fileURLWithPath: path)
                let parentDir = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try pngData.write(to: fileURL, options: .atomic)
            }

            return BrowserScreenshotResult(
                tabId: tabId,
                mimeType: "image/png",
                base64Data: pngData.base64EncodedString(),
                savedPath: path
            )
        }
    }

    public func press(tabId: String, key: String) async throws -> String {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let script = pressKeyJS(key: key)
            let rawResult = try await handle.webView.evaluateJavaScript(script)
            try validateJSActionResult(rawResult, action: "press \(key)")

            return "Pressed \(key) on \(tabId)"
        }
    }

    public func wait(
        tabId: String,
        selector: String?,
        text: String?,
        timeoutSecs: Double
    ) async throws -> Bool {
        _ = try requireOpenRecord(tabId: tabId)
        let initialHandle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(initialHandle) {
            let clampedTimeout = min(max(timeoutSecs.isFinite ? timeoutSecs : 10.0, 0.1), 120.0)
            let script = waitConditionJS(selector: selector, text: text)
            let deadline = ContinuousClock.now + .seconds(clampedTimeout)

            while true {
                _ = try requireOpenRecord(tabId: tabId)
                let handle = try requireTabHandle(tabId: tabId)

                if let raw = try? await handle.webView.evaluateJavaScript(script) {
                    if let matched = raw as? Bool, matched {
                        return true
                    }
                    if let num = raw as? NSNumber, num.boolValue {
                        return true
                    }
                }

                if ContinuousClock.now >= deadline {
                    return false
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    public func back(tabId: String) async throws -> String {
        let record = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let didGoBack = handle.webView.canGoBack
            if didGoBack {
                handle.delegate.beginNavigation()
                handle.webView.goBack()
                try? await handle.delegate.waitForLoad(urlDescription: "back", timeoutSeconds: 10.0)
            }

            let currentURL = handle.webView.url?.absoluteString ?? record.url
            let resolvedURL = currentURL.isEmpty ? record.url : currentURL
            if didGoBack {
                _ = try ledger.navigate(tabId: tabId, url: resolvedURL)
            }
            let currentTitle = handle.webView.title ?? record.title
            handle.window.title = makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: currentTitle)
            return resolvedURL
        }
    }

    public func reload(tabId: String) async throws -> String {
        let record = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            handle.delegate.beginNavigation()
            handle.webView.reload()
            try? await handle.delegate.waitForLoad(urlDescription: record.url, timeoutSeconds: 15.0)

            let currentURL = handle.webView.url?.absoluteString ?? record.url
            let resolvedURL = currentURL.isEmpty ? record.url : currentURL
            _ = try ledger.navigate(tabId: tabId, url: resolvedURL)
            let currentTitle = handle.webView.title ?? record.title
            handle.window.title = makeWindowTitle(profile: record.profile, tabId: record.tabId, pageTitle: currentTitle)
            return resolvedURL
        }
    }

    public func logs(tabId: String, clear: Bool) async throws -> [DiagnosticEntry] {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        return try await withActiveTab(handle) {
            let entries = handle.diagnostics.entries()
            if clear {
                handle.diagnostics.clear()
            }
            return entries
        }
    }

    private func closeTabSync(tabId: String) throws -> BrowserTabInfo {
        let record = try ledger.closeTab(tabId: tabId)
        if let handle = tabs.removeValue(forKey: tabId) {
            tabOrder.removeAll { $0 == tabId }
            handle.delegate.cancelAll(error: SessionError.tabClosed(tabId: tabId))
            handle.webView.stopLoading()
            handle.tearDown()
            handle.window.orderOut(nil)
            handle.window.close()
            updateActivationPolicyIfNoWindowsVisible()
        }
        return BrowserTabInfo(record: record)
    }

    public func closeTab(tabId: String) async throws -> BrowserTabInfo {
        try closeTabSync(tabId: tabId)
    }

    public func showWindow(tabId: String?, visible: Bool) async throws -> String {
        try await showWindow(tabId: tabId, visible: visible, message: nil)
    }

    public func showWindow(tabId: String?, visible: Bool, message: String?) async throws -> String {
        if let tabId {
            _ = try requireOpenRecord(tabId: tabId)
            let handle = try requireTabHandle(tabId: tabId)
            return try await withActiveTab(handle) {
                if visible {
                    presentWindow(for: handle, message: message, resetDefaultIfNil: !handle.window.isVisible)
                    return "Shown window for \(handle.tabId) (profile: \(handle.profile))"
                } else {
                    handle.completeHandoff(status: "cancelled", hideWindow: true)
                    return "Hidden window for \(handle.tabId) (profile: \(handle.profile))"
                }
            }
        }

        if visible {
            let handle = try resolveTargetTabForShow(tabId: nil)
            return try await withActiveTab(handle) {
                presentWindow(for: handle, message: message, resetDefaultIfNil: !handle.window.isVisible)
                return "Shown window for \(handle.tabId) (profile: \(handle.profile))"
            }
        } else {
            let now = Self.nowMs()
            for handle in tabs.values {
                handle.lastActiveAtMs = now
                handle.inFlightCount += 1
                handle.completeHandoff(status: "cancelled", hideWindow: true)
                handle.inFlightCount = max(0, handle.inFlightCount - 1)
            }
            updateActivationPolicyIfNoWindowsVisible()
            return "Hidden all browser windows"
        }
    }

    public func showWindowAndWait(tabId: String?, message: String?) async throws -> HandoffResult {
        let handle = try resolveTargetTabForShow(tabId: tabId)
        return try await withActiveTab(handle) {
            presentWindow(for: handle, message: message, resetDefaultIfNil: true)
            return await handle.waitForHandoff()
        }
    }

    private func resolveTargetTabForShow(tabId: String?) throws -> TabHandle {
        if let tabId {
            _ = try requireOpenRecord(tabId: tabId)
            return try requireTabHandle(tabId: tabId)
        }
        guard let targetId = tabOrder.last(where: { tabs[$0] != nil }),
              let handle = tabs[targetId]
        else {
            throw WebKitEngineError.noOpenTabs
        }
        return handle
    }

    private func presentWindow(for handle: TabHandle, message: String?, resetDefaultIfNil: Bool) {
        if let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            handle.footerView.updateMessage(message)
        } else if resetDefaultIfNil {
            handle.footerView.updateMessage(HandoffDefaults.showMessage)
        }
        handle.footerView.updateLocation(url: handle.webView.url)
        NSApp.setActivationPolicy(.regular)
        handle.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Returns a summary of known profiles, their deterministic store UUIDs, and open tab counts.
    public func profilesSummary() async -> JSONValue {
        let openTabs = ledger.listTabs(profile: nil)
        var countsByProfile: [String: Int] = [:]
        for tab in openTabs {
            countsByProfile[tab.profile, default: 0] += 1
        }
        let persistedIdentifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
        let persistedSet = Set(persistedIdentifiers)

        var allProfiles = knownProfiles
        for entry in profileIndex.load() {
            allProfiles.insert(entry.name)
        }
        let sortedProfiles = allProfiles
            .filter { !StoreId.isEphemeralProfile($0) }
            .sorted()

        let profileEntries: [JSONValue] = sortedProfiles.map { profile in
            let uuid = StoreId.uuid(for: profile)
            return .object([
                "profile": .string(profile),
                "storeId": .string(uuid.uuidString),
                "openTabs": .int(Int64(countsByProfile[profile] ?? 0)),
                "persisted": .bool(persistedSet.contains(uuid)),
            ])
        }

        return .object([
            "profiles": .array(profileEntries),
            "persistedStoreCount": .int(Int64(persistedIdentifiers.count)),
        ])
    }

    // MARK: - Helpers

    private func withActiveTab<T>(
        _ handle: TabHandle,
        _ body: @MainActor () async throws -> T
    ) async throws -> T {
        handle.lastActiveAtMs = Self.nowMs()
        handle.inFlightCount += 1
        defer {
            handle.inFlightCount = max(0, handle.inFlightCount - 1)
            handle.lastActiveAtMs = Self.nowMs()
        }
        return try await body()
    }

    private func currentActivitySnapshots() -> [TabActivitySnapshot] {
        tabs.values.map { handle in
            TabActivitySnapshot(
                tabId: handle.tabId,
                lastActiveAtMs: handle.lastActiveAtMs,
                isVisible: handle.window.isVisible,
                isBusy: handle.inFlightCount > 0
            )
        }
    }

    private static func nowMs() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970 * 1000))
    }

    private func dataStore(for normalizedProfile: String) -> WKWebsiteDataStore {
        if let cached = dataStores[normalizedProfile] {
            return cached
        }
        let storeId = StoreId.uuid(for: normalizedProfile)
        let store = WKWebsiteDataStore(forIdentifier: storeId)
        dataStores[normalizedProfile] = store
        return store
    }

    private func requireOpenRecord(tabId: String) throws -> TabRecord {
        if let record = ledger.tab(for: tabId) {
            return record
        }
        if ledger.closedTabs.contains(tabId) {
            throw SessionError.tabClosed(tabId: tabId)
        }
        throw SessionError.tabNotFound(tabId: tabId)
    }

    private func requireTabHandle(tabId: String) throws -> TabHandle {
        guard let handle = tabs[tabId] else {
            if ledger.closedTabs.contains(tabId) {
                throw SessionError.tabClosed(tabId: tabId)
            }
            throw SessionError.tabNotFound(tabId: tabId)
        }
        return handle
    }

    private func normalizeURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return URL(string: "about:blank")!
        }
        if trimmed.contains("://")
            || trimmed.hasPrefix("about:")
            || trimmed.hasPrefix("data:")
            || trimmed.hasPrefix("file:")
        {
            guard let url = URL(string: trimmed) else {
                throw WebKitEngineError.invalidURL(trimmed)
            }
            return url
        }
        guard let url = URL(string: "https://\(trimmed)") else {
            throw WebKitEngineError.invalidURL(trimmed)
        }
        return url
    }

    private func validateJSActionResult(_ rawResult: Any?, action: String) throws {
        guard let jsonString = rawResult as? String,
              let decoded = try? JSONDecoder().decode(JSActionResponse.self, from: Data(jsonString.utf8))
        else {
            throw WebKitEngineError.jsActionFailed("Unexpected JS response while performing \(action)")
        }
        if !decoded.ok {
            throw WebKitEngineError.jsActionFailed(decoded.error ?? "Failed to \(action)")
        }
    }

    private func updateActivationPolicyIfNoWindowsVisible() {
        let anyVisible = tabs.values.contains { $0.window.isVisible }
        if !anyVisible {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func makeWindowTitle(profile: String, tabId: String, pageTitle: String) -> String {
        let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Vapor Browser — \(profile) [\(tabId)]"
        }
        return "\(trimmed) — \(profile) [\(tabId)]"
    }

    private static func convertToJSONValue(_ raw: Any?) -> JSONValue {
        guard let raw else {
            return .null
        }
        if raw is NSNull {
            return .null
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let doubleVal = num.doubleValue
            if doubleVal.isFinite && doubleVal.rounded() == doubleVal,
               doubleVal >= Double(Int64.min),
               doubleVal <= Double(Int64.max)
            {
                return .int(num.int64Value)
            }
            return .double(doubleVal)
        }
        if let arr = raw as? [Any] {
            return .array(arr.map { convertToJSONValue($0) })
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: JSONValue] = [:]
            for (k, v) in dict {
                mapped[k] = convertToJSONValue(v)
            }
            return .object(mapped)
        }
        return .string(String(describing: raw))
    }
}
