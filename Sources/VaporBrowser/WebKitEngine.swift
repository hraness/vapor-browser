import AppKit
import Foundation
import VaporBrowserCore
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
        }
    }
}

/// Per-tab WebKit navigation and UI delegate that coordinates async load completion.
@MainActor
final class TabNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var isLoading = false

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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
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
}

/// Live WebKit tab container pairing a `WKWebView` with an offscreen/hidden `NSWindow`.
@MainActor
final class TabHandle {
    let tabId: String
    let profile: String
    let window: NSWindow
    let webView: WKWebView
    let delegate: TabNavigationDelegate

    init(tabId: String, profile: String, dataStore: WKWebsiteDataStore) {
        self.tabId = tabId
        self.profile = profile

        let rect = NSRect(x: 0, y: 0, width: 1280, height: 860)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Vapor Browser — \(profile) [\(tabId)]"
        window.isReleasedWhenClosed = false
        window.center()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: rect, configuration: config)
        webView.autoresizingMask = [.width, .height]

        let delegate = TabNavigationDelegate()
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate

        window.contentView = webView

        self.window = window
        self.webView = webView
        self.delegate = delegate
    }
}

private struct JSActionResponse: Decodable {
    let ok: Bool
    let error: String?
    let ref: String?
    let tag: String?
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
    private var ledger = BrowserSessionLedger()
    private var tabs: [String: TabHandle] = [:]
    private var tabOrder: [String] = []
    private var dataStores: [String: WKWebsiteDataStore] = [:]
    private var knownProfiles: Set<String> = [StoreId.defaultProfile]

    public init() {}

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
        let targetURL = try normalizeURL(rawURL)
        let record = try ledger.openTab(profile: profile, url: targetURL.absoluteString)
        knownProfiles.insert(record.profile)

        let store = dataStore(for: record.profile)
        let handle = TabHandle(tabId: record.tabId, profile: record.profile, dataStore: store)
        tabs[record.tabId] = handle
        tabOrder.append(record.tabId)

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

    public func navigate(tabId: String, url rawURL: String) async throws -> BrowserTabInfo {
        let targetURL = try normalizeURL(rawURL)
        let record = try ledger.navigate(tabId: tabId, url: targetURL.absoluteString)
        let handle = try requireTabHandle(tabId: tabId)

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

    public func snapshot(tabId: String) async throws -> PageSnapshot {
        let existing = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        let rawResult = try await handle.webView.evaluateJavaScript(snapshotExtractionJS)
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
            textPreview: payload.textPreview
        )
    }

    public func click(tabId: String, ref: String, epoch: UInt64) async throws -> BrowserActionResult {
        let record = try ledger.validateAction(tabId: tabId, ref: ref, expectedEpoch: epoch)
        let handle = try requireTabHandle(tabId: tabId)
        let canonicalRef = SnapshotRef.parse(ref) ?? ref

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

    public func eval(tabId: String, expression: String) async throws -> BrowserEvalResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        let rawResult = try await handle.webView.evaluateJavaScript(expression)
        let value = Self.convertToJSONValue(rawResult)
        return BrowserEvalResult(tabId: tabId, value: value)
    }

    public func screenshot(tabId: String, path: String?) async throws -> BrowserScreenshotResult {
        _ = try requireOpenRecord(tabId: tabId)
        let handle = try requireTabHandle(tabId: tabId)

        let config = WKSnapshotConfiguration()
        let image = try await handle.webView.takeSnapshot(configuration: config)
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

    public func closeTab(tabId: String) async throws -> BrowserTabInfo {
        let record = try ledger.closeTab(tabId: tabId)
        if let handle = tabs.removeValue(forKey: tabId) {
            tabOrder.removeAll { $0 == tabId }
            handle.delegate.cancelAll(error: SessionError.tabClosed(tabId: tabId))
            handle.webView.stopLoading()
            handle.window.orderOut(nil)
            handle.window.close()
            updateActivationPolicyIfNoWindowsVisible()
        }
        return BrowserTabInfo(record: record)
    }

    public func showWindow(tabId: String?, visible: Bool) async throws -> String {
        if let tabId {
            _ = try requireOpenRecord(tabId: tabId)
            let handle = try requireTabHandle(tabId: tabId)
            if visible {
                NSApp.setActivationPolicy(.regular)
                handle.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return "Shown window for \(handle.tabId) (profile: \(handle.profile))"
            } else {
                handle.window.orderOut(nil)
                updateActivationPolicyIfNoWindowsVisible()
                return "Hidden window for \(handle.tabId) (profile: \(handle.profile))"
            }
        }

        if visible {
            guard let targetId = tabOrder.last(where: { tabs[$0] != nil }),
                  let handle = tabs[targetId]
            else {
                throw WebKitEngineError.noOpenTabs
            }
            NSApp.setActivationPolicy(.regular)
            handle.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return "Shown window for \(handle.tabId) (profile: \(handle.profile))"
        } else {
            for handle in tabs.values {
                handle.window.orderOut(nil)
            }
            updateActivationPolicyIfNoWindowsVisible()
            return "Hidden all browser windows"
        }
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

        let sortedProfiles = knownProfiles.sorted()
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
