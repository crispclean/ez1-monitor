// Draws WattBar's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// Drawn with Core Graphics rather than SF Symbols, which may not be used in app icons.
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The 1024 × 1024 master, on Apple's macOS icon grid (an 824 pt rounded square).
func drawIcon(in ctx: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x101830))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Night-blue background, lighter at the top.
    let background = CGGradient(colorsSpace: space, colors: [color(0x34467A), color(0x111A33)] as CFArray,
                                locations: [0, 1])!
    ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    let sun = CGPoint(x: 512, y: 512)

    // The sun's disc.
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: sun.x - 250, y: sun.y - 250, width: 500, height: 500))
    ctx.clip()
    let disc = CGGradient(colorsSpace: space, colors: [color(0xFFE066), color(0xFF8A1F)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(disc, start: CGPoint(x: sun.x, y: sun.y + 250), end: CGPoint(x: sun.x, y: sun.y - 250),
                           options: [])
    ctx.restoreGState()

    // A white bolt on the sun.
    let bolt = CGMutablePath()
    bolt.addLines(between: [
        CGPoint(x: 566, y: 710), CGPoint(x: 398, y: 488), CGPoint(x: 500, y: 488),
        CGPoint(x: 458, y: 314), CGPoint(x: 626, y: 538), CGPoint(x: 524, y: 538),
    ])
    bolt.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: color(0x6A2A00, 0.45))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)   // one shadow for fill and stroke together
    ctx.addPath(bolt)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(22)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: .fillStroke)
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // A faint highlight along the top edge.
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0xFFFFFF, 0.12))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    drawIcon(in: ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try png(size: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(size: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try png(size: 1024).write(to: resources.appendingPathComponent("AppIcon.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
print("Wrote Resources/AppIcon.icns and Resources/AppIcon.png")
