#!/usr/bin/env bash
set -euo pipefail

# Generates a crisp macOS darkroom cinema-reel AppIcon.icns using Swift CoreGraphics + iconutil
OUT_ICNS="${1:-$(cd "$(dirname "$0")/.." && pwd)/Resources/AppIcon.icns}"
mkdir -p "$(dirname "$OUT_ICNS")"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ICONSET="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

swift - "$ICONSET" << 'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Darkroom squircle base (#090A0D -> #181B25)
    let inset = s * 0.06
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = s * 0.22
    let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.15, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.035, green: 0.04, blue: 0.055, alpha: 1.0).cgColor
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])

    // Subtle tungsten radial ambient glow
    let glowColors = [
        NSColor(calibratedRed: 0.91, green: 0.66, blue: 0.29, alpha: 0.34).cgColor,
        NSColor(calibratedRed: 0.91, green: 0.66, blue: 0.29, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.5, y: s * 0.54), startRadius: s * 0.04, endCenter: CGPoint(x: s * 0.5, y: s * 0.5), endRadius: s * 0.48, options: [])

    // 35mm film sprockets along top & bottom
    ctx.setFillColor(NSColor(calibratedRed: 0.91, green: 0.66, blue: 0.29, alpha: 0.26).cgColor)
    let spCount = 7
    let spW = s * 0.065
    let spH = s * 0.045
    let spGap = (rect.width - CGFloat(spCount) * spW) / CGFloat(spCount + 1)
    for i in 0..<spCount {
        let x = rect.minX + spGap + CGFloat(i) * (spW + spGap)
        let topR = CGRect(x: x, y: rect.maxY - s * 0.115, width: spW, height: spH)
        let botR = CGRect(x: x, y: rect.minY + s * 0.07, width: spW, height: spH)
        ctx.addPath(CGPath(roundedRect: topR, cornerWidth: spH * 0.3, cornerHeight: spH * 0.3, transform: nil))
        ctx.addPath(CGPath(roundedRect: botR, cornerWidth: spH * 0.3, cornerHeight: spH * 0.3, transform: nil))
    }
    ctx.fillPath()

    // Outer tungsten cinema reel ring
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let ringR = s * 0.255
    ctx.setStrokeColor(NSColor(calibratedRed: 0.91, green: 0.66, blue: 0.29, alpha: 0.95).cgColor)
    ctx.setLineWidth(max(1.2, s * 0.036))
    ctx.addArc(center: center, radius: ringR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // Inner amber play triangle (cinema projector beam)
    let triR = s * 0.125
    ctx.setFillColor(NSColor(calibratedRed: 0.95, green: 0.72, blue: 0.35, alpha: 1.0).cgColor)
    ctx.move(to: CGPoint(x: center.x - triR * 0.55, y: center.y - triR * 0.85))
    ctx.addLine(to: CGPoint(x: center.x - triR * 0.55, y: center.y + triR * 0.85))
    ctx.addLine(to: CGPoint(x: center.x + triR * 0.98, y: center.y))
    ctx.closePath()
    ctx.fillPath()

    // Crisp rim highlight
    ctx.resetClip()
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.91, green: 0.66, blue: 0.29, alpha: 0.45).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    let pngData = rep.representation(using: .png, properties: [:])!
    try pngData.write(to: outDir.appendingPathComponent(filename))
}
SWIFT

iconutil -c icns "$ICONSET" -o "$OUT_ICNS"
echo "✅ Generated brand AppIcon.icns at $OUT_ICNS"
