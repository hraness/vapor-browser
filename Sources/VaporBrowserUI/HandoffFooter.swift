import AppKit
import Foundation
import WebKit

/// Minimal custom dark-surface action button for the native handoff footer.
/// Uses pure GPU-composited `CALayer` state transitions (hover + press) with zero Aqua chrome.
@MainActor
final class HandoffActionButton: NSButton {
    private let normalColor: NSColor
    private let hoverColor: NSColor
    private let highlightedColor: NSColor
    private let normalBorderColor: NSColor?
    private let hoverBorderColor: NSColor?
    private let horizontalPadding: CGFloat
    private let minHeight: CGFloat
    private var isHovered = false {
        didSet {
            if isHovered != oldValue {
                updateLayerColors(animated: true)
            }
        }
    }
    private var hoverTrackingArea: NSTrackingArea?

    override var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                updateLayerColors(animated: false)
            }
        }
    }

    override var isEnabled: Bool {
        didSet { updateLayerColors(animated: false) }
    }

    func setLabel(_ label: String) {
        let attributes = attributedTitle.length > 0 ? attributedTitle.attributes(at: 0, effectiveRange: nil) : [:]
        attributedTitle = NSAttributedString(string: label, attributes: attributes)
        invalidateIntrinsicContentSize()
    }

    init(
        title: String,
        font: NSFont,
        textColor: NSColor,
        backgroundColor: NSColor,
        hoverBackgroundColor: NSColor,
        highlightedBackgroundColor: NSColor,
        borderColor: NSColor? = nil,
        hoverBorderColor: NSColor? = nil,
        horizontalPadding: CGFloat = 16,
        minHeight: CGFloat = 34
    ) {
        self.normalColor = backgroundColor
        self.hoverColor = hoverBackgroundColor
        self.highlightedColor = highlightedBackgroundColor
        self.normalBorderColor = borderColor
        self.hoverBorderColor = hoverBorderColor ?? borderColor
        self.horizontalPadding = horizontalPadding
        self.minHeight = minHeight
        super.init(frame: .zero)

        isBordered = false
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )

        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        if borderColor != nil || hoverBorderColor != nil {
            layer?.borderWidth = 1
        }
        updateLayerColors(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(
            width: max(base.width + horizontalPadding * 2, 76),
            height: max(base.height + 10, minHeight)
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    private func updateLayerColors(animated: Bool) {
        let targetBg = !isEnabled ? normalColor.withAlphaComponent(0.35)
            : (isHighlighted ? highlightedColor : (isHovered ? hoverColor : normalColor))
        let targetBorder = isHovered ? hoverBorderColor : normalBorderColor
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = targetBg.cgColor
        if let targetBorder {
            layer?.borderColor = targetBorder.cgColor
        }
        CATransaction.commit()
    }
}

/// High-legibility matte Rex charcoal (`#1e1f22`) handoff action footer pinned below a `WKWebView`.
@MainActor
public final class HandoffFooterView: NSView {
    public static let height: CGFloat = 68

    private let profile: String
    private let messageLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let cancelButton: HandoffActionButton
    private let doneButton: HandoffActionButton
    private let statusDot = NSView()

    public private(set) var isHandoffActive = true

    public var onDone: (() -> Void)?
    public var onCancel: (() -> Void)?
    public var onHide: (() -> Void)?

    public init(profile: String, initialMessage: String, initialURL: URL? = nil) {
        self.profile = profile

        let primaryFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .semibold)
        let secondaryFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let primaryColor = NSColor(srgbRed: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF2 / 255.0, alpha: 1.0)
        let mutedColor = NSColor(srgbRed: 0x8E / 255.0, green: 0x91 / 255.0, blue: 0x98 / 255.0, alpha: 1.0)
        let terracotta = NSColor(srgbRed: 0xE8 / 255.0, green: 0x5D / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
        let terracottaHover = NSColor(srgbRed: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0x39 / 255.0, alpha: 1.0)
        let terracottaPressed = NSColor(srgbRed: 0xCC / 255.0, green: 0x4E / 255.0, blue: 0x20 / 255.0, alpha: 1.0)

        self.messageLabel = NSTextField(wrappingLabelWithString: initialMessage)
        messageLabel.font = primaryFont
        messageLabel.textColor = primaryColor
        messageLabel.maximumNumberOfLines = 2
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.usesSingleLineMode = false
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        self.subtitleLabel = NSTextField(labelWithString: Self.formatSubtitle(profile: profile, url: initialURL))
        subtitleLabel.font = secondaryFont
        subtitleLabel.textColor = mutedColor
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        self.cancelButton = HandoffActionButton(
            title: "Cancel",
            font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium),
            textColor: NSColor(srgbRed: 0xD2 / 255.0, green: 0xD4 / 255.0, blue: 0xDA / 255.0, alpha: 1.0),
            backgroundColor: NSColor(white: 1.0, alpha: 0.08),
            hoverBackgroundColor: NSColor(white: 1.0, alpha: 0.12),
            highlightedBackgroundColor: NSColor(white: 1.0, alpha: 0.16),
            borderColor: NSColor(white: 1.0, alpha: 0.14),
            hoverBorderColor: NSColor(white: 1.0, alpha: 0.22),
            horizontalPadding: 14,
            minHeight: 34
        )
        cancelButton.keyEquivalent = "\u{1b}" // Esc
        cancelButton.keyEquivalentModifierMask = []
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"

        self.doneButton = HandoffActionButton(
            title: "Return to agent",
            font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold),
            textColor: NSColor.white,
            backgroundColor: terracotta,
            hoverBackgroundColor: terracottaHover,
            highlightedBackgroundColor: terracottaPressed,
            borderColor: nil,
            horizontalPadding: 18,
            minHeight: 34
        )
        doneButton.keyEquivalent = "\r"
        doneButton.keyEquivalentModifierMask = [.command] // Cmd+Return
        doneButton.toolTip = "Return control to the agent and keep this page open (⌘↩)"

        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: Self.height))

        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = NSColor(
            srgbRed: 0x1E / 255.0,
            green: 0x1F / 255.0,
            blue: 0x22 / 255.0,
            alpha: 1.0
        ).cgColor
        translatesAutoresizingMaskIntoConstraints = false

        cancelButton.target = self
        cancelButton.action = #selector(handleCancelClick)
        doneButton.target = self
        doneButton.action = #selector(handleDoneClick)

        // 1pt top hairline (#ffffff @ 12%)
        let hairline = NSView()
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        hairline.translatesAutoresizingMaskIntoConstraints = false

        // 8pt warm terracotta status dot
        statusDot.wantsLayer = true
        statusDot.layer?.backgroundColor = terracotta.cgColor
        statusDot.layer?.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [messageLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let buttonStack = NSStackView(views: [cancelButton, doneButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 10
        buttonStack.setContentHuggingPriority(.required, for: .horizontal)
        buttonStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        buttonStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(hairline)
        addSubview(statusDot)
        addSubview(textStack)
        addSubview(buttonStack)

        NSLayoutConstraint.activate([
            // WKWebView has no intrinsic height. A minimum alone lets this footer
            // consume the entire content view and collapse the page to zero.
            heightAnchor.constraint(equalToConstant: Self.height),

            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),

            statusDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            statusDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),

            textStack.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -16),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            buttonStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            buttonStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updateMessage(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            messageLabel.stringValue = trimmed
        }
    }

    public func updateLocation(url: URL?) {
        subtitleLabel.stringValue = Self.formatSubtitle(profile: profile, url: url)
    }

    public func beginHandoff(message: String) {
        isHandoffActive = true
        updateMessage(message)
        doneButton.setLabel("Return to agent")
        doneButton.isEnabled = true
        cancelButton.setLabel("Cancel")
        cancelButton.toolTip = "Cancel handoff and hide this window (Esc)"
        statusDot.layer?.backgroundColor = NSColor(srgbRed: 0xE8 / 255.0, green: 0x5D / 255.0, blue: 0x2A / 255.0, alpha: 1).cgColor
    }

    public func finishHandoff(status: String) {
        isHandoffActive = false
        let returned = status == "done"
        updateMessage(returned ? "Control returned. Page stays open." : "Handoff cancelled. Agent has control.")
        doneButton.setLabel(returned ? "Returned" : "Cancelled")
        doneButton.isEnabled = false
        cancelButton.setLabel("Hide")
        cancelButton.toolTip = "Hide this window (Esc)"
        statusDot.layer?.backgroundColor = NSColor(srgbRed: 0x8E / 255.0, green: 0x91 / 255.0, blue: 0x98 / 255.0, alpha: 1).cgColor
    }

    @objc private func handleDoneClick() {
        guard isHandoffActive else { return }
        onDone?()
    }

    @objc private func handleCancelClick() {
        if isHandoffActive { onCancel?() }
        else { onHide?() }
    }

    static func formatSubtitle(profile: String, url: URL?) -> String {
        if let host = url?.host, !host.isEmpty {
            return "profile: \(profile) · \(host)"
        }
        if let scheme = url?.scheme, !scheme.isEmpty, let abs = url?.absoluteString, abs != "about:blank" {
            return "profile: \(profile) · \(abs)"
        }
        return "profile: \(profile)"
    }
}

/// Assembles a vertical container view with `WKWebView` above `HandoffFooterView` inside an `NSWindow`.
@MainActor
public func installHandoffContentView(
    in window: NSWindow,
    webView: WKWebView,
    profile: String,
    initialMessage: String,
    initialURL: URL? = nil
) -> HandoffFooterView {
    window.contentMinSize = NSSize(width: 560, height: 388)
    let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
    container.wantsLayer = true
    container.layerContentsRedrawPolicy = .onSetNeedsDisplay
    container.autoresizingMask = [.width, .height]

    webView.translatesAutoresizingMaskIntoConstraints = false
    let footer = HandoffFooterView(
        profile: profile,
        initialMessage: initialMessage,
        initialURL: initialURL
    )

    container.addSubview(webView)
    container.addSubview(footer)

    NSLayoutConstraint.activate([
        webView.topAnchor.constraint(equalTo: container.topAnchor),
        webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        webView.bottomAnchor.constraint(equalTo: footer.topAnchor),

        footer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])

    window.contentView = container
    return footer
}
