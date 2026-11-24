import AppKit

/// The app icon: the monster in dark ink on a bright tile, with warm eyes and mouth.
/// `bmd --icon <file>` renders it at 1024 px for `scripts/make-icon.sh`.
enum AppIcon {
    private static let palette: [Character: UInt32] = [
        "X": 0x0D0F14,  // body
        "e": 0xFFB443,  // eyes
        "m": 0xE5484D,  // inside of the mouth
        "t": 0xF4F1E4,  // teeth
    ]
    private static let tile: UInt32 = 0x53D8FB
    private static let border: UInt32 = 0x9BE9FF
    private static let shadow: UInt32 = 0x2A9CC0

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// Draws the icon into the current graphics context, in a square of `side` points at `origin`.
    static func draw(at origin: NSPoint, side: CGFloat) {
        let rows = Monster.idleA.rows
        let scale = side / 1024
        // Apple's macOS icon grid: an 824 pt rounded tile centred on a 1024 pt canvas.
        let tileRect = NSRect(x: origin.x + 100 * scale, y: origin.y + 100 * scale, width: 824 * scale, height: 824 * scale)
        let shape = NSBezierPath(roundedRect: tileRect, xRadius: 185 * scale, yRadius: 185 * scale)
        color(tile).setFill()
        shape.fill()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        let columns = rows.map(\.count).max() ?? 1
        // Whole-number pixel size and origin, or neighbouring blocks show hairline seams.
        let pixel = (min(640 / CGFloat(columns), 560 / CGFloat(rows.count))).rounded(.down) * scale
        let width = CGFloat(columns) * pixel, height = CGFloat(rows.count) * pixel
        let left = (tileRect.midX - width / 2).rounded(), top = (tileRect.midY + height / 2).rounded()

        func blocks(offset: CGFloat = 0, _ fill: (Character) -> NSColor?) {
            for (y, row) in rows.enumerated() {
                for (x, character) in row.enumerated() {
                    guard let paint = fill(character) else { continue }
                    paint.setFill()
                    NSRect(x: left + CGFloat(x) * pixel + offset, y: top - CGFloat(y + 1) * pixel - offset, width: pixel, height: pixel).fill()
                }
            }
        }
        // Hard drop shadow, half a block down and right.
        blocks(offset: pixel * 0.5) { palette[$0] == nil ? nil : color(shadow) }
        blocks { palette[$0].map(color) }
        NSGraphicsContext.restoreGraphicsState()

        color(border).setStroke()
        let edge = NSBezierPath(roundedRect: tileRect.insetBy(dx: 8 * scale, dy: 8 * scale), xRadius: 177 * scale, yRadius: 177 * scale)
        edge.lineWidth = 16 * scale
        edge.stroke()
    }

    /// Writes the icon as a PNG. `preview` adds Dock and Finder-list sizes on light and dark strips.
    static func render(to path: String, preview: Bool = false) {
        let width = preview ? 1024 + 420 : 1024
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(at: .zero, side: 1024)
        if preview {
            NSColor(white: 0.93, alpha: 1).setFill()
            NSRect(x: 1024, y: 512, width: 420, height: 512).fill()
            NSColor(white: 0.14, alpha: 1).setFill()
            NSRect(x: 1024, y: 0, width: 420, height: 512).fill()
            for base in [CGFloat(512), 0] {
                draw(at: NSPoint(x: 1060, y: base + 150), side: 256)
                draw(at: NSPoint(x: 1320, y: base + 280), side: 96)
                draw(at: NSPoint(x: 1344, y: base + 190), side: 48)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }
}
