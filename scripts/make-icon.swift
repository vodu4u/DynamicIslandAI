// Renders the AI Island app icon (original artwork) to an .iconset and builds Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824/1024 body with ~185/1024 corner radius.
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: s * 185 / 1024, cornerHeight: s * 185 / 1024, transform: nil)

    // Soft drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                  color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Body: deep night gradient.
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(red: 0.11, green: 0.11, blue: 0.16, alpha: 1).cgColor,
        NSColor(red: 0.07, green: 0.07, blue: 0.10, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.minY), options: [])

    // Glow below the island: warm (left) to cool (right), like several AIs at work.
    // The island, centred: the whole icon is about it.
    let pillW = body.width * 0.7, pillH = body.width * 0.27
    let pill = CGRect(x: body.midX - pillW / 2, y: body.midY - pillH / 2, width: pillW, height: pillH)
    // Warm light from the lower left, cool from the upper right, meeting in violet behind the island:
    // big, soft, eased falloffs (several stops) so it reads as light, not as blobs.
    func light(_ color: NSColor, at c: CGPoint, radius: CGFloat, strength: CGFloat) {
        let stops: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
        let colors = stops.map { t -> CGColor in
            let a = strength * pow(1 - t, 2.2) // eased: bright core, long quiet tail
            return color.withAlphaComponent(a).cgColor
        }
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: stops)!
        ctx.saveGState()
        ctx.setBlendMode(.screen) // light adds up, never muddies the colours
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
        ctx.restoreGState()
    }
    let bw = body.width
    light(NSColor(red: 1.0, green: 0.28, blue: 0.42, alpha: 1), at: CGPoint(x: body.minX + bw * 0.08, y: body.minY + bw * 0.1), radius: bw * 0.95, strength: 0.92)
    light(NSColor(red: 0.18, green: 0.52, blue: 1.0, alpha: 1), at: CGPoint(x: body.maxX - bw * 0.08, y: body.maxY - bw * 0.1), radius: bw * 0.95, strength: 0.92)
    light(NSColor(red: 0.6, green: 0.4, blue: 1.0, alpha: 1), at: CGPoint(x: body.midX, y: body.midY), radius: bw * 0.5, strength: 0.22)

    // The island itself.
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025, color: NSColor.black.withAlphaComponent(0.6).cgColor)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // Hairline highlight on the island edge.
    ctx.addPath(CGPath(roundedRect: pill.insetBy(dx: s * 0.002, dy: s * 0.002), cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.setLineWidth(max(1, s * 0.004))
    ctx.strokePath()

    // Activity dot inside the island (right side), like the live status indicator.
    let d = pillH * 0.3
    let dot = CGRect(x: pill.maxX - pillH * 0.5 - d / 2, y: pill.midY - d / 2, width: d, height: d)
    let dotGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(red: 0.45, green: 0.95, blue: 0.65, alpha: 1).cgColor,
        NSColor(red: 0.15, green: 0.75, blue: 0.45, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: dot)
    ctx.clip()
    ctx.drawLinearGradient(dotGrad, start: CGPoint(x: dot.midX, y: dot.maxY), end: CGPoint(x: dot.midX, y: dot.minY), options: [])
    ctx.restoreGState()

    // Four-point spark on the left: the agent working inside the island.
    let c = CGPoint(x: pill.minX + pillH * 0.6, y: pill.midY)
    let r = pillH * 0.34, w = r * 0.16
    let spark = CGMutablePath()
    spark.move(to: CGPoint(x: c.x, y: c.y + r))
    spark.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    spark.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    spark.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    spark.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    ctx.saveGState()
    ctx.addPath(spark)
    ctx.clip()
    let sparkGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor.white.cgColor,
        NSColor(white: 0.86, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sparkGrad, start: CGPoint(x: c.x - r, y: c.y + r), end: CGPoint(x: c.x + r, y: c.y - r), options: [])
    ctx.restoreGState()

    // Subtle top sheen.
    let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor.white.withAlphaComponent(0.08).cgColor, NSColor.white.withAlphaComponent(0).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.midY), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try! render(1024).write(to: resources.appendingPathComponent("AppIcon-1024.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try! p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
