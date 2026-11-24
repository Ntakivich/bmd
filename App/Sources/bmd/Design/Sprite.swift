import AppKit
import SwiftUI

/// A small bitmap described as rows of characters. In one colour, `X` and `t` (teeth) are ink
/// and everything else is empty; the app icon also colours `e` (eyes) and `m` (mouth).
struct Sprite: Equatable {
    let rows: [String]
    var width: Int { rows.map(\.count).max() ?? 0 }
    var height: Int { rows.count }

    func forEachPixel(_ body: (Int, Int) -> Void) {
        for (y, row) in rows.enumerated() {
            for (x, character) in row.enumerated() where character == "X" || character == "t" { body(x, y) }
        }
    }

    /// Renders as an image; `template` images take the menu bar's colour automatically.
    func image(pixel: CGFloat, color: NSColor = .black, template: Bool = false) -> NSImage {
        let size = NSSize(width: CGFloat(width) * pixel, height: CGFloat(height) * pixel)
        let image = NSImage(size: size, flipped: true) { _ in
            color.setFill()
            forEachPixel { x, y in
                NSRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel).fill()
            }
            return true
        }
        image.isTemplate = template
        return image
    }
}

struct SpriteView: View {
    let sprite: Sprite
    var pixel: CGFloat = Theme.unit
    var color: Color = Theme.text

    var body: some View {
        Canvas { context, _ in
            var path = Path()
            sprite.forEachPixel { x, y in
                path.addRect(CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel))
            }
            context.fill(path, with: .color(color))
        }
        .frame(width: CGFloat(sprite.width) * pixel, height: CGFloat(sprite.height) * pixel)
        .accessibilityHidden(true)
    }
}

/// The bmd monster: horns like the stems of a "b" and a "d", eyes where their bowls
/// would be, and a mouth full of teeth in the middle. Two idle frames (it shuffles its
/// feet) and one alert frame (eyes wide).
enum Monster {
    private static let head = [
        "XX................XX",
        "XX................XX",
        "XX................XX",
        "XXX..............XXX",
        "XXXXXXXXXXXXXXXXXXXX",
    ]
    private static let eyes = [
        "XXeeXXXXXXXXXXXXeeXX",
        "XXeeXXXXXXXXXXXXeeXX",
    ]
    private static let wideEyes = [
        "XeeeeXXXXXXXXXXeeeeX",
        "XeeeeXXXXXXXXXXeeeeX",
    ]
    private static let jaw = [
        "XXXXXXXXXXXXXXXXXXXX",
        "XXXXtmtmtmmtmtmtXXXX",
        "XXXXmmmmmmmmmmmmXXXX",
        "XXXXtmtmtmmtmtmtXXXX",
        ".XXXXXXXXXXXXXXXXXX.",
    ]

    private static let tiredEyes = [
        "XXXXXXXXXXXXXXXXXXXX",
        "XeeeeXXXXXXXXXXeeeeX",
    ]
    private static let sickEyes = [
        "XeXeXXXXXXXXXXXeXeXX",
        "XXeXXXXXXXXXXXXXeXXX",
    ]
    private static let frown = [
        "XXXXXXXXXXXXXXXXXXXX",
        "XXXXXXmmmmmmmmXXXXXX",
        "XXXXmmXXXXXXXXmmXXXX",
        "XXXXXXXXXXXXXXXXXXXX",
        ".XXXXXXXXXXXXXXXXXX.",
    ]

    private static let happyEyes = [
        "XXXeXXXXXXXXXXXXeXXX",
        "XXeXeXXXXXXXXXXeXeXX",
    ]
    private static let blinkEyes = [
        "XXXXXXXXXXXXXXXXXXXX",
        "XXeeXXXXXXXXXXXXeeXX",
    ]
    private static let feetIn = ["..XXX..........XXX.."]
    private static let feetOut = [".XXX............XXX."]

    static let happyA = Sprite(rows: head + happyEyes + jaw + feetIn)
    static let happyB = Sprite(rows: head + happyEyes + jaw + feetOut)
    static let blink = Sprite(rows: head + blinkEyes + jaw + feetIn)
    static let tired = Sprite(rows: head + tiredEyes + jaw + feetIn)
    static let tiredBlink = Sprite(rows: head + blinkEyes + frown + feetIn)
    static let sick = Sprite(rows: head + sickEyes + frown + feetOut)

    static let idleA = Sprite(rows: head + eyes + jaw + ["..XXX..........XXX.."])
    static let idleB = Sprite(rows: head + eyes + jaw + [".XXX............XXX."])
    static let alert = Sprite(rows: head + wideEyes + jaw + ["..XXX..........XXX.."])
}
