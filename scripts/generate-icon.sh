#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_ICNS="${1:-$REPO_ROOT/Resources/AppIcon.icns}"

TMP_DIR="$(mktemp -d /tmp/vapor-icon.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR" "$(dirname "$OUT_ICNS")"

echo "==> Rendering macOS AppIcon.iconset via CoreGraphics..."

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func makeSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    // Smooth continuous-curvature rounded rect matching macOS Big Sur+ squircle proportions.
    let path = CGMutablePath()
    let minX = rect.minX
    let minY = rect.minY
    let maxX = rect.maxX
    let maxY = rect.maxY
    let r = min(radius, min(rect.width, rect.height) * 0.5)
    let k: CGFloat = 0.5522847498 * 1.12 // slightly fuller superellipse handle
    let c = r * (1.0 - k)

    path.move(to: CGPoint(x: minX + r, y: minY))
    path.addLine(to: CGPoint(x: maxX - r, y: minY))
    path.addCurve(
        to: CGPoint(x: maxX, y: minY + r),
        control1: CGPoint(x: maxX - c, y: minY),
        control2: CGPoint(x: maxX, y: minY + c)
    )
    path.addLine(to: CGPoint(x: maxX, y: maxY - r))
    path.addCurve(
        to: CGPoint(x: maxX - r, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - c),
        control2: CGPoint(x: maxX - c, y: maxY)
    )
    path.addLine(to: CGPoint(x: minX + r, y: maxY))
    path.addCurve(
        to: CGPoint(x: minX, y: maxY - r),
        control1: CGPoint(x: minX + c, y: maxY),
        control2: CGPoint(x: minX, y: maxY - c)
    )
    path.addLine(to: CGPoint(x: minX, y: minY + r))
    path.addCurve(
        to: CGPoint(x: minX + r, y: minY),
        control1: CGPoint(x: minX, y: minY + c),
        control2: CGPoint(x: minX + c, y: minY)
    )
    path.closeSubpath()
    return path
}

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
}

func renderIcon(pixelSize: Int) -> CGImage {
    let s = CGFloat(pixelSize)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Standard macOS icon canvas margin (~9.76% per side => 824pt squircle inside 1024pt canvas)
    let inset = s * 0.098
    let tileRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let cornerRadius = tileRect.width * 0.225
    let squircle = makeSquirclePath(in: tileRect, radius: cornerRadius)

    // 1. Subtle outer drop shadow + matte obsidian base (#18191c)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.036,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.42])
    )
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x18191C))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to squircle and paint subtle obsidian vertical depth gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0x222429), color(0x18191C), color(0x131417)] as CFArray,
        locations: [0.0, 0.48, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY),
        options: []
    )

    // Subtle warm terracotta radial ambient glow behind the upper-right focal dot
    let cx = tileRect.midX
    let cy = tileRect.midY
    let globeR = tileRect.width * 0.285
    let dotCenter = CGPoint(x: cx + globeR * 0.72, y: cy + globeR * 0.72)

    let glowGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0xE85D2A, alpha: 0.22), color(0xE85D2A, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: dotCenter,
        startRadius: 0,
        endCenter: dotCenter,
        endRadius: tileRect.width * 0.42,
        options: []
    )

    // 3. Crisp browser/globe reticle geometry (#f0f0f2)
    let strokeW = max(1.0, s * 0.025)
    let fineStrokeW = max(0.85, s * 0.017)

    // Outer globe ring
    ctx.setStrokeColor(color(0xF0F0F2, alpha: 0.90))
    ctx.setLineWidth(strokeW)
    ctx.strokeEllipse(in: CGRect(x: cx - globeR, y: cy - globeR, width: globeR * 2, height: globeR * 2))

    // Meridian ellipse (only draw internal grid cleanly at >= 32px so 16px stays crisp)
    if pixelSize >= 32 {
        ctx.setStrokeColor(color(0xF0F0F2, alpha: 0.34))
        ctx.setLineWidth(fineStrokeW)
        let meridianW = globeR * 0.98
        ctx.strokeEllipse(in: CGRect(x: cx - meridianW * 0.5, y: cy - globeR, width: meridianW, height: globeR * 2))

        // Equator horizontal line
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - globeR, y: cy))
        ctx.addLine(to: CGPoint(x: cx + globeR, y: cy))
        ctx.strokePath()
    }

    // Cardinal reticle ticks extending outside the globe ring
    let tickInner = globeR + strokeW * 1.15
    let tickOuter = globeR + tileRect.width * 0.075
    ctx.setStrokeColor(color(0xF0F0F2, alpha: 0.50))
    ctx.setLineWidth(fineStrokeW)
    ctx.setLineCap(.round)

    let cardinals: [(CGFloat, CGFloat)] = [(0, 1), (0, -1), (1, 0), (-1, 0)]
    for (dx, dy) in cardinals {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx + dx * tickInner, y: cy + dy * tickInner))
        ctx.addLine(to: CGPoint(x: cx + dx * tickOuter, y: cy + dy * tickOuter))
        ctx.strokePath()
    }

    // 4. Warm terracotta (#e85d2a) dynamic vapor wave sweeping across the globe
    let wavePath = CGMutablePath()
    let wStart = CGPoint(x: cx - globeR * 0.88, y: cy - globeR * 0.24)
    let wMid1 = CGPoint(x: cx - globeR * 0.30, y: cy - globeR * 0.62)
    let wMid2 = CGPoint(x: cx + globeR * 0.24, y: cy + globeR * 0.52)
    let wEnd = CGPoint(x: cx + globeR * 0.86, y: cy + globeR * 0.14)
    wavePath.move(to: wStart)
    wavePath.addCurve(to: wEnd, control1: wMid1, control2: wMid2)

    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: s * 0.025,
        color: color(0xE85D2A, alpha: 0.55)
    )
    ctx.addPath(wavePath)
    ctx.setStrokeColor(color(0xE85D2A, alpha: 1.0))
    ctx.setLineWidth(max(1.4, s * 0.036))
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Focal terracotta status dot at upper-right orbit
    let dotR = max(1.6, tileRect.width * 0.064)
    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: s * 0.024,
        color: color(0xE85D2A, alpha: 0.70)
    )
    ctx.setFillColor(color(0xE85D2A, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))
    ctx.restoreGState()

    // Inner specular highlight on the dot
    if pixelSize >= 64 {
        let hiR = dotR * 0.34
        ctx.setFillColor(color(0xFFFFFF, alpha: 0.45))
        ctx.fillEllipse(in: CGRect(
            x: dotCenter.x - dotR * 0.36 - hiR * 0.5,
            y: dotCenter.y + dotR * 0.30 - hiR * 0.5,
            width: hiR * 2,
            height: hiR * 2
        ))
    }

    ctx.restoreGState() // end squircle clip

    // 6. Crisp subtle #ffffff@12% inner rim around the squircle
    let rimInset = max(0.5, s * 0.004)
    let rimRect = tileRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = makeSquirclePath(in: rimRect, radius: max(1, cornerRadius - rimInset))
    ctx.addPath(rimPath)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.12))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination for \(url.path)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG for \(url.path)"])
    }
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, size) in specs {
    let img = renderIcon(pixelSize: size)
    try savePNG(img, to: outDir.appendingPathComponent(filename))
}
SWIFT

echo "==> Packing $OUT_ICNS via iconutil..."
iconutil -c icns "$ICONSET_DIR" -o "$OUT_ICNS"
echo "==> Generated $OUT_ICNS ($(wc -c < "$OUT_ICNS" | tr -d ' ') bytes)"
