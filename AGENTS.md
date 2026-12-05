# Vapor Browser (`vapor-browser`) — Agent Instructions

## Native macOS UI & Performance Standard

- **Always use custom Rex-native UI components**: Never use stock macOS `NSMenu` popups, `NSPopUpButton`, SwiftUI `Menu`, `Picker`, `.contextMenu`, or stock Aqua `NSButton`/chrome for in-app selectors, menus, buttons, or overlays. (The standard macOS app menu bar for Copy/Paste/Quit in `main.swift` is the only system `NSMenu`.)
- **GPU-composited 120Hz responsiveness**: All native AppKit views and custom controls must be layer-backed (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`), use `CALayer` / `CATransaction` for hover and press state transitions (never CPU `draw(_:)` mutation for state changes), and match Vapor's matte charcoal (`#1e1f22`) palette and monospace typography.
- **Smooth scrolling**: Any scrollable native surface in Vapor Browser must use layer-backed `NSScrollView` (`wantsLayer = true`, `layerContentsRedrawPolicy = .onSetNeedsDisplay`) with custom matte overlay scrollers — never unstyled Aqua scrollers or layout-churning scroll containers.

## Build & Verification

- Verify macOS builds with:
  ```bash
  swift build --disable-sandbox -Xswiftc -warnings-as-errors
  ```
- Run tests with:
  ```bash
  swift test
  ```
