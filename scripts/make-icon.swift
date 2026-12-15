import AppKit

// Usage: make-icon <output.iconset>
// Draws the app icon: a Wi-Fi glyph inside a usage gauge on a blue tile.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let size = CGFloat(pixels)
    // macOS icon grid: the tile is ~80% of the canvas, leaving room for its shadow.
    let inset = size * 0.1
    let tile = NSRect(x: inset, y: inset + size * 0.01, width: size - 2 * inset, height: size - 2 * inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.012)
    shadow.shadowBlurRadius = size * 0.03
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.56, blue: 1.00, alpha: 1),
               ending: NSColor(calibratedRed: 0.05, green: 0.20, blue: 0.62, alpha: 1))!
        .draw(in: shape, angle: -90)

    // Usage gauge: a 270° track open at the bottom, two thirds filled.
    let center = NSPoint(x: tile.midX, y: tile.midY)
    let radius = tile.width * 0.33
    let lineWidth = tile.width * 0.075
    func arc(sweep: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: 225, endAngle: 225 - sweep, clockwise: true)
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        return path
    }
    NSColor.white.withAlphaComponent(0.2).setStroke()
    arc(sweep: 270).stroke()
    NSColor(calibratedRed: 1.00, green: 0.72, blue: 0.20, alpha: 1).setStroke()
    arc(sweep: 185).stroke()

    let config = NSImage.SymbolConfiguration(pointSize: tile.width * 0.31, weight: .bold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let s = symbol.size
        symbol.draw(in: NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2 + tile.width * 0.01,
                               width: s.width, height: s.height))
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                       ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
                       ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(pixels).write(to: output.appendingPathComponent("icon_\(name).png"))
}
