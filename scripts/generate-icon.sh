#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_ICNS="${1:-$REPO_ROOT/Resources/AppIcon.icns}"
MARK_SVG="$REPO_ROOT/Resources/VaporMark.svg"
PREVIEW_DIR="${VAPOR_ICON_PREVIEW_DIR:-}"

TMP_DIR="$(mktemp -d /tmp/vapor-icon.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR" "$(dirname "$OUT_ICNS")"

echo "==> Rendering macOS AppIcon.iconset via CoreGraphics..."

swift - "$ICONSET_DIR" "$MARK_SVG" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

// The brand asset uses only absolute move/cubic/close commands. Decode those
// exact coordinates instead of approximating the Euler ribbons with new curves.
func brandPath(_ data: String) -> CGPath {
    let expression = try! NSRegularExpression(pattern: "[MCZ]|-?[0-9]+(?:\\.[0-9]+)?")
    let range = NSRange(data.startIndex..., in: data)
    let tokens = expression.matches(in: data, range: range).map {
        String(data[Range($0.range, in: data)!])
    }
    let path = CGMutablePath()
    var index = 0
    func number() -> CGFloat {
        defer { index += 1 }
        return CGFloat(Double(tokens[index])!)
    }
    while index < tokens.count {
        let command = tokens[index]
        index += 1
        switch command {
        case "M":
            path.move(to: CGPoint(x: number(), y: number()))
        case "C":
            let first = CGPoint(x: number(), y: number())
            let second = CGPoint(x: number(), y: number())
            let end = CGPoint(x: number(), y: number())
            path.addCurve(to: end, control1: first, control2: second)
        case "Z":
            path.closeSubpath()
        default:
            fatalError("Unsupported canonical mark command: \(command)")
        }
    }
    return path
}

final class BrandAsset: NSObject, XMLParserDelegate {
    var depth = 0
    var paths: [CGPath] = []
    var maskPaths: [String] = []
    var visiblePaths: [String] = []
    var maskStroke: CGFloat = 0

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        guard elementName == "path", let data = attributes["d"] else { return }
        if depth == 2 {
            visiblePaths.append(data)
            paths.append(brandPath(data))
        } else {
            maskPaths.append(data)
            let width = CGFloat(Double(attributes["stroke-width"]!)!)
            precondition(maskStroke == 0 || maskStroke == width, "Brand masks must agree")
            maskStroke = width
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }
}

let brand = BrandAsset()
let parser = XMLParser(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))!
parser.delegate = brand
precondition(parser.parse(), "Cannot parse canonical Vapor mark")
precondition(brand.paths.count == 3 && brand.maskPaths.count == 2)
precondition(brand.maskPaths.allSatisfy { $0 == brand.visiblePaths[0] })

func drawBrand(in context: CGContext, pixelSize: Int, center: CGPoint, colorSpace: CGColorSpace) {
    let mark = CGContext(data: nil, width: pixelSize, height: pixelSize,
                         bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixelSize) * 0.0064
    mark.translateBy(x: center.x - 50 * scale, y: center.y + 50 * scale)
    mark.scaleBy(x: scale, y: -scale) // SVG coordinates grow downwards.
    mark.setFillColor(color(0xF2F2F0))
    for path in brand.paths.dropFirst() {
        mark.addPath(path)
        mark.fillPath()
    }
    // Preserve the SVG's two identical knockout masks, including their rounded
    // clearance, on a separate transparent layer so globe detail is unaffected.
    mark.setBlendMode(.clear)
    mark.setLineWidth(brand.maskStroke)
    mark.setLineJoin(.round)
    mark.setLineCap(.round)
    mark.addPath(brand.paths[0])
    mark.drawPath(using: .fillStroke)
    mark.setBlendMode(.normal)
    mark.addPath(brand.paths[0])
    mark.fillPath()
    let size = CGFloat(pixelSize)
    context.draw(mark.makeImage()!, in: CGRect(x: 0, y: 0, width: size, height: size))
}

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

    // 1. The main Vapor icon's matte charcoal plate and standard canvas margin.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.036,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.42])
    )
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x141414))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Match the canonical Vapor plate's restrained charcoal depth.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [color(0x1C1C1C), color(0x0D0D0D)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY),
        options: []
    )

    let cx = tileRect.midX
    let cy = tileRect.midY
    let globeR = s * 0.28
    let strokeW = max(0.8, s * 0.017)

    // 3. A quiet terracotta globe distinguishes Browser without competing with
    // the family mark. At small Dock sizes only its outer silhouette remains.
    ctx.setStrokeColor(color(0xE85D2A, alpha: 0.88))
    ctx.setLineWidth(strokeW)
    ctx.strokeEllipse(in: CGRect(x: cx - globeR, y: cy - globeR, width: globeR * 2, height: globeR * 2))

    if pixelSize >= 64 {
        ctx.saveGState()
        // Leave the central mark and its negative space free of globe wires.
        ctx.addRect(tileRect)
        let clearR = s * 0.225
        ctx.addEllipse(in: CGRect(x: cx - clearR, y: cy - clearR, width: clearR * 2, height: clearR * 2))
        ctx.clip(using: .evenOdd)
        ctx.setStrokeColor(color(0xE85D2A, alpha: 0.32))
        ctx.setLineWidth(max(0.75, s * 0.010))
        let meridianW = globeR * 0.94
        ctx.strokeEllipse(in: CGRect(x: cx - meridianW * 0.5, y: cy - globeR, width: meridianW, height: globeR * 2))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - globeR, y: cy))
        ctx.addLine(to: CGPoint(x: cx + globeR, y: cy))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 4. Exact canonical Euler/clothoid ribbons, in the main app's ivory ink.
    drawBrand(in: ctx, pixelSize: pixelSize, center: CGPoint(x: cx, y: cy), colorSpace: cs)

    ctx.restoreGState() // end squircle clip

    // 5. The same fine ivory rim as the main app, not a second focal accent.
    let rimInset = s * 0.002
    let rimRect = tileRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = makeSquirclePath(in: rimRect, radius: max(1, cornerRadius - rimInset))
    ctx.addPath(rimPath)
    ctx.setStrokeColor(color(0xF2F2F0, alpha: 0.14))
    ctx.setLineWidth(max(0.5, s * 0.004))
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
if [[ -n "$PREVIEW_DIR" ]]; then
    mkdir -p "$PREVIEW_DIR"
    cp "$ICONSET_DIR/"*.png "$PREVIEW_DIR/"
    echo "==> Saved icon size previews to $PREVIEW_DIR"
fi
echo "==> Generated $OUT_ICNS ($(wc -c < "$OUT_ICNS" | tr -d ' ') bytes)"
