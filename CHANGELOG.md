# Changelog

All notable changes to Vapor Browser will be documented in this file.

## 0.2.1

- Added Sparkle 2 automatic updates (`SPUStandardUpdaterController`) for `VaporBrowser.app` when running in daemon mode (`vapor-browser serve`), with embedded `Sparkle.framework`, inside-out code signing, and signed `appcast.xml` feed.
- Added `vapor-browser check-updates` CLI subcommand to inspect version and Sparkle appcast feed status.
- Migrated macOS release pipeline to the shared `hraness/.github/.github/workflows/macos-swiftpm-release.yml@main` workflow with Xcode 16.3+ selection, Developer ID signing, notarization, and stapling.
- Kept `VaporBrowserCore` and `VaporBrowserCoreTests` zero-dependency and Linux-compatible by scoping Sparkle and the macOS executable target under `#if os(macOS)`.
