import AppKit
import VaporBrowserUI
import WebKit

/// Renders README and website screenshots from the shipping handoff UI.
///
/// `vapor-browser render-marketing <dir>` builds the same content view a real handoff window uses
/// (`installHandoffContentView`), loads a synthetic sign-in page into a non-persistent `WKWebView`,
/// and writes 2x PNGs. The window stays offscreen and can never become key, no profile is read,
/// and no network request is made.
@MainActor
enum MarketingRenderer {
    private static let contentSize = NSSize(width: 1040, height: 700)
    private static let scale: CGFloat = 2
    private static let host = "console.fernhill.example"

    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        func showOffscreen() {
            setFrameOrigin(NSPoint(x: -12000, y: -12000))
            orderBack(nil)
            setFrameOrigin(NSPoint(x: -12000, y: -12000))
        }
    }

    private struct Scene {
        let name: String
        let path: String
        let body: String
        let message: String
        let returned: Bool
    }

    private static let scenes: [Scene] = [
        Scene(
            name: "handoff-sign-in.png",
            path: "/sign-in",
            body: signInBody,
            message: "Sign in to Fernhill once. Agents reuse this profile afterwards.",
            returned: false
        ),
        Scene(
            name: "handoff-two-factor.png",
            path: "/sign-in/verify",
            body: twoFactorBody,
            message: "Enter the code from your authenticator, then choose Return to agent.",
            returned: false
        ),
        Scene(
            name: "handoff-returned.png",
            path: "/projects/atlas/deployments",
            body: dashboardBody,
            message: "",
            returned: true
        ),
    ]

    static func renderAll(to outputDir: String) throws -> [String] {
        let directory = URL(fileURLWithPath: outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        var written: [String] = []
        for scene in scenes {
            let url = directory.appendingPathComponent(scene.name)
            try render(scene, to: url)
            written.append(url.path)
        }
        return written
    }

    private static func render(_ scene: Scene, to url: URL) throws {
        let window = OffscreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: contentSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WKWebView(frame: .zero, configuration: configuration)
        let pageURL = URL(string: "https://\(host)\(scene.path)")
        let footer = installHandoffContentView(
            in: window,
            webView: page,
            profile: "work",
            initialMessage: scene.message.isEmpty ? "Returning control." : scene.message,
            initialURL: pageURL
        )
        if scene.returned {
            footer.finishHandoff(status: "done")
        }

        window.showOffscreen()
        window.contentView?.layoutSubtreeIfNeeded()
        page.loadHTMLString(document(scene.body), baseURL: nil)
        try spin(until: { !page.isLoading }, what: "page load for \(scene.name)")
        // One more turn so fonts and layout settle before the snapshot.
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        window.contentView?.layoutSubtreeIfNeeded()

        let pageImage = try snapshot(page)
        let footerSize = footer.bounds.size
        guard let footerRep = bitmap(pointSize: footerSize) else {
            throw RenderError("could not allocate the footer bitmap")
        }
        footer.cacheDisplay(in: footer.bounds, to: footerRep)

        let total = NSSize(width: page.frame.width, height: page.frame.height + footerSize.height)
        guard let canvas = bitmap(pointSize: total),
              let context = NSGraphicsContext(bitmapImageRep: canvas)
        else {
            throw RenderError("could not allocate the output bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        pageImage.draw(in: NSRect(x: 0, y: footerSize.height, width: page.frame.width, height: page.frame.height))
        footerRep.draw(in: NSRect(origin: .zero, size: footerSize))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = canvas.representation(using: .png, properties: [:]) else {
            throw RenderError("could not encode \(url.lastPathComponent)")
        }
        try data.write(to: url, options: .atomic)
    }

    private static func snapshot(_ page: WKWebView) throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        // Ask WebKit to rasterize at 2x regardless of the (absent) screen's backing scale.
        configuration.snapshotWidth = NSNumber(value: Double(page.frame.width * scale))
        var result: Result<NSImage, Error>?
        page.takeSnapshot(with: configuration) { image, error in
            if let image {
                result = .success(image)
            } else {
                result = .failure(error ?? RenderError("snapshot returned nothing"))
            }
        }
        try spin(until: { result != nil }, what: "page snapshot")
        guard let result else { throw RenderError("snapshot timed out") }
        return try result.get()
    }

    private static func bitmap(pointSize: NSSize) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((pointSize.width * scale).rounded()),
            pixelsHigh: Int((pointSize.height * scale).rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        rep?.size = pointSize
        return rep
    }

    private static func spin(until done: () -> Bool, what: String, timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !done() {
            guard Date() < deadline else { throw RenderError("timed out waiting for \(what)") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    struct RenderError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: - Synthetic pages (a made-up service; nothing here contacts a network)

    private static func document(_ body: String) -> String {
        """
        <!doctype html><html lang="en"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width">
        <style>
        :root{--ink:#16181d;--muted:#676d79;--line:#e3e5ea;--paper:#f6f6f3;--card:#fff;--brand:#1f5f4a;--brand-ink:#fff}
        *{box-sizing:border-box}
        body{margin:0;background:var(--paper);color:var(--ink);font:15px/1.5 -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;-webkit-font-smoothing:antialiased}
        header{display:flex;align-items:center;gap:10px;padding:18px 28px;border-bottom:1px solid var(--line);background:var(--card)}
        .mark{width:22px;height:22px;border-radius:6px;background:var(--brand);position:relative}
        .mark:after{content:"";position:absolute;left:6px;top:6px;width:10px;height:10px;border-radius:50%;background:var(--paper)}
        .brand{font-weight:650;letter-spacing:-.01em}
        .crumb{color:var(--muted)}
        .spacer{flex:1}
        .who{color:var(--muted);font-size:13px}
        main.center{max-width:404px;margin:64px auto 0;padding:0 16px}
        .card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:30px}
        h1{font-size:23px;line-height:1.25;letter-spacing:-.02em;margin:0 0 8px}
        p{margin:0 0 18px;color:var(--muted)}
        label{display:block;font-size:13px;font-weight:600;margin:0 0 6px}
        input.field{width:100%;font:inherit;padding:10px 12px;border:1px solid #cfd3da;border-radius:8px;background:#fff;color:var(--ink);margin:0 0 14px}
        input.field.focus{border-color:var(--brand);box-shadow:0 0 0 3px rgba(31,95,74,.16)}
        .btn{display:block;width:100%;font:inherit;font-weight:600;padding:11px 14px;border-radius:8px;border:1px solid var(--brand);background:var(--brand);color:var(--brand-ink);text-align:center}
        .btn.ghost{background:#fff;color:var(--ink);border-color:#cfd3da;margin-top:10px}
        .rule{display:flex;align-items:center;gap:10px;color:var(--muted);font-size:12px;margin:16px 0 6px}
        .rule:before,.rule:after{content:"";flex:1;height:1px;background:var(--line)}
        .codes{display:grid;grid-template-columns:repeat(6,1fr);gap:8px;margin:0 0 18px}
        .codes span{height:52px;border:1px solid #cfd3da;border-radius:8px;display:grid;place-items:center;font:600 22px ui-monospace,"SF Mono",monospace;background:#fff}
        .codes span.on{border-color:var(--brand);box-shadow:0 0 0 3px rgba(31,95,74,.16)}
        .codes span.caret:after{content:"";width:2px;height:24px;background:var(--brand)}
        .fine{font-size:13px;color:var(--muted);margin:16px 0 0;text-align:center}
        .fine b{color:var(--ink);font-weight:600}
        main.app{max-width:900px;margin:30px auto 0;padding:0 28px}
        .row{display:flex;align-items:center;gap:12px}
        h2{font-size:21px;letter-spacing:-.02em;margin:0}
        .pill{font-size:12px;font-weight:600;padding:3px 9px;border-radius:999px;background:#e4f1ec;color:var(--brand)}
        .pill.wait{background:#fdf0dc;color:#8a5a12}
        table{width:100%;border-collapse:collapse;margin-top:18px;background:var(--card);border:1px solid var(--line);border-radius:12px;overflow:hidden}
        th,td{text-align:left;padding:13px 16px;border-bottom:1px solid var(--line);font-size:14px}
        th{font-size:12px;color:var(--muted);font-weight:600;text-transform:uppercase;letter-spacing:.04em;background:#fbfbf9}
        tr:last-child td{border-bottom:0}
        td.mono{font-family:ui-monospace,"SF Mono",monospace;font-size:13px;color:var(--muted)}
        .banner{margin-top:18px;padding:12px 16px;border:1px solid #cfe5dc;background:#eef7f3;border-radius:10px;color:#1c4a3b;font-size:14px}
        </style>
        \(body)
        </html>
        """
    }

    private static let signInBody = """
    <header><span class="mark"></span><span class="brand">Fernhill</span><span class="crumb">Console</span></header>
    <main class="center"><div class="card">
      <h1>Sign in to Fernhill</h1>
      <p>Use your work account to open the deployment console.</p>
      <label>Work email</label>
      <input class="field" value="dev@atlas-team.example" readonly>
      <label>Password</label>
      <input class="field focus" type="password" value="correct-horse-battery" readonly>
      <div class="btn">Continue</div>
      <div class="rule">or</div>
      <div class="btn ghost">Sign in with a passkey</div>
    </div>
    <p class="fine">Single sign-on is managed by your workspace admin.</p></main>
    """

    private static let twoFactorBody = """
    <header><span class="mark"></span><span class="brand">Fernhill</span><span class="crumb">Console</span></header>
    <main class="center"><div class="card">
      <h1>Two-step verification</h1>
      <p>Enter the 6-digit code from your authenticator app for <b style="color:#16181d">dev@atlas-team.example</b>.</p>
      <div class="codes"><span class="on">4</span><span class="on">1</span><span class="on">9</span><span class="on caret"></span><span></span><span></span></div>
      <div class="btn">Verify</div>
      <div class="btn ghost">Use a recovery code</div>
    </div>
    <p class="fine">Keep this device signed in for <b>30 days</b>.</p></main>
    """

    private static let dashboardBody = """
    <header><span class="mark"></span><span class="brand">Fernhill</span><span class="crumb">Console / atlas</span><span class="spacer"></span><span class="who">dev@atlas-team.example</span></header>
    <main class="app">
      <div class="row"><h2>Deployments</h2><span class="pill">Production healthy</span></div>
      <div class="banner">Signed in. This session stays in the <b>work</b> profile for every agent that uses it.</div>
      <table>
        <tr><th>Deployment</th><th>Branch</th><th>Status</th><th>Commit</th><th>When</th></tr>
        <tr><td>atlas-api</td><td>main</td><td><span class="pill">Live</span></td><td class="mono">9f2c1ab</td><td>4 min ago</td></tr>
        <tr><td>atlas-web</td><td>main</td><td><span class="pill">Live</span></td><td class="mono">41d07e3</td><td>22 min ago</td></tr>
        <tr><td>atlas-web</td><td>fix/flaky-sync-test</td><td><span class="pill wait">Preview building</span></td><td class="mono">c80be52</td><td>just now</td></tr>
        <tr><td>atlas-worker</td><td>main</td><td><span class="pill">Live</span></td><td class="mono">7ab3390</td><td>2 h ago</td></tr>
      </table>
    </main>
    """
}
