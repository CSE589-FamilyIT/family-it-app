import AppKit
import Foundation

// Reproducible Mamo app icon: the smiling teal rock on a sand tile. No downloaded assets.
// Usage: swift Scripts/GenerateIcon.swift FamilyIT/Resources/Assets.xcassets/AppIcon.appiconset
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let sand = NSColor(calibratedRed: 0xED / 255, green: 0xEB / 255, blue: 0xE2 / 255, alpha: 1)
let teal = NSColor(calibratedRed: 0x11 / 255, green: 0x3C / 255, blue: 0x42 / 255, alpha: 1)

func rockPath(scale s: CGFloat, origin o: CGPoint) -> NSBezierPath {
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: o.x + x * s, y: o.y + y * s) }
    let path = NSBezierPath()
    path.move(to: p(65.91, 51.2))
    path.curve(to: p(138, 44), controlPoint1: p(88.76, 38.63), controlPoint2: p(126.28, 41.91))
    path.curve(to: p(180, 106), controlPoint1: p(165.64, 48.92), controlPoint2: p(184, 70))
    path.curve(to: p(112, 168), controlPoint1: p(176, 142), controlPoint2: p(150, 166))
    path.curve(to: p(26, 132), controlPoint1: p(78, 170), controlPoint2: p(39.87, 162.06))
    path.curve(to: p(65.91, 51.2), controlPoint1: p(14, 106), controlPoint2: p(25.91, 73.2))
    path.close()
    return path
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    let px = CGFloat(size)
    let image = NSImage(size: NSSize(width: px, height: px), flipped: true) { frame in
        // macOS icon grid: ~10% margin around a rounded tile.
        let tile = frame.insetBy(dx: px * 0.09, dy: px * 0.09)
        sand.setFill()
        NSBezierPath(roundedRect: tile, xRadius: px * 0.18, yRadius: px * 0.18).fill()
        // Rock drawn in a 200-unit box filling ~78% of the tile, nudged up to center its visual mass.
        let s = tile.width * 0.78 / 200
        let o = CGPoint(x: tile.midX - 103 * s, y: tile.midY - 106 * s)
        teal.setFill()
        rockPath(scale: s, origin: o).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: o.x + 79 * s, y: o.y + 97 * s, width: 14 * s, height: 14 * s)).fill()
        NSBezierPath(ovalIn: NSRect(x: o.x + 118.5 * s, y: o.y + 92.5 * s, width: 15 * s, height: 15 * s)).fill()
        let smile = NSBezierPath()
        smile.move(to: NSPoint(x: o.x + 90 * s, y: o.y + 126 * s))
        smile.curve(to: NSPoint(x: o.x + 130 * s, y: o.y + 122 * s),
                    controlPoint1: NSPoint(x: o.x + (90 + 2.0 / 3 * 20) * s, y: o.y + (126 + 2.0 / 3 * 15) * s),
                    controlPoint2: NSPoint(x: o.x + (130 - 2.0 / 3 * 20) * s, y: o.y + (122 + 2.0 / 3 * 19) * s))
        smile.lineWidth = 6 * s
        smile.lineCapStyle = .round
        NSColor.white.setStroke()
        smile.stroke()
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(
        to: directory.appendingPathComponent("Icon\(size).png"))
}
