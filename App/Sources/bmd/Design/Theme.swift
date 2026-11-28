import AppKit
import BMDCore
import CoreText
import SwiftUI

/// The 8-bit look: a fixed palette, two pixel fonts, hard edges, a 4-point grid.
enum Theme {
    static let background = Color(hex: 0x0D0F14)
    static let panel = Color(hex: 0x161A22)
    static let line = Color(hex: 0x2E3546)
    static let text = Color(hex: 0xE8E6D9)
    static let dim = Color(hex: 0x8089A0)
    static let safe = Color(hex: 0x5BE37D)
    static let attention = Color(hex: 0xFFB443)
    static let danger = Color(hex: 0xFF5A5A)
    static let accent = Color(hex: 0x53D8FB)

    /// One "pixel" of the interface, in points.
    static let unit: CGFloat = 2
    static let gap: CGFloat = 8

    /// Chunky display font for titles, buttons and labels. Use sizes that are multiples of 8.
    static func display(_ size: CGFloat = 8) -> Font {
        fontsAvailable ? .custom("Press Start 2P", fixedSize: size) : .system(size: size + 2, weight: .bold, design: .monospaced)
    }

    /// Readable terminal font for body text and numbers.
    static func body(_ size: CGFloat = 18) -> Font {
        fontsAvailable ? .custom("VT323", fixedSize: size) : .system(size: size - 4, design: .monospaced)
    }

    private static let fontsAvailable: Bool = registerFonts()

    /// Registers the bundled fonts for this process. Inside the app bundle the Info.plist
    /// already does this; the explicit call covers running the bare executable in development.
    private static func registerFonts() -> Bool {
        var folders: [URL] = []
        if let resources = Bundle.main.resourceURL { folders.append(resources.appendingPathComponent("Fonts")) }
        if !SystemInfo.isSandboxed, let override = ProcessInfo.processInfo.environment["BMD_FONTS"] { folders.append(URL(fileURLWithPath: override)) }
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "ttf" {
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            }
        }
        return NSFont(name: "PressStart2P-Regular", size: 8) != nil && NSFont(name: "VT323-Regular", size: 16) != nil
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

/// Movement in discrete steps instead of smooth easing, like tiles dropping into place.
struct StepAnimation: CustomAnimation {
    var duration: TimeInterval
    var steps: Int

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duration else { return nil }
        let progress = (time / duration * Double(steps)).rounded(.down) / Double(steps)
        return value.scaled(by: progress)
    }
}

extension Animation {
    /// The app's only transition style. Honour Reduce Motion by passing `nil` instead.
    static func stepped(_ duration: TimeInterval = 0.16, steps: Int = 4) -> Animation {
        Animation(StepAnimation(duration: duration, steps: steps))
    }
}
