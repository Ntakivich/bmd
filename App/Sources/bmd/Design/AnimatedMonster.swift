import AppKit
import BMDCore
import SwiftUI

extension HealthMood {
    /// One frame: what is drawn and where, in sprite pixels.
    struct Pose: Equatable {
        var sprite: Sprite
        var x = 0
        var y = 0
    }

    /// Hops when great, shuffles and blinks when fine, nods off when tired, shivers when sick.
    var poses: [Pose] {
        switch self {
        case .unknown: [Pose(sprite: Monster.idleA), Pose(sprite: Monster.alert)]
        case .great:
            [Pose(sprite: Monster.happyA), Pose(sprite: Monster.happyB, y: -1), Pose(sprite: Monster.happyA), Pose(sprite: Monster.idleA)]
        case .fine: [Pose(sprite: Monster.idleA), Pose(sprite: Monster.idleB), Pose(sprite: Monster.idleA), Pose(sprite: Monster.blink)]
        case .tired: [Pose(sprite: Monster.tired), Pose(sprite: Monster.tired), Pose(sprite: Monster.tiredBlink)]
        case .sick: [Pose(sprite: Monster.sick), Pose(sprite: Monster.sick, x: 1)]
        }
    }

    var seconds: Double {
        switch self {
        case .great: 0.45
        case .sick: 0.5
        case .unknown, .fine: 0.9
        case .tired: 1.3
        }
    }

    var color: Color {
        switch self {
        case .unknown: Theme.accent
        case .great: Theme.safe
        case .fine: Theme.attention
        case .tired: Theme.attention
        case .sick: Theme.danger
        }
    }
}

/// The monster in a mood. Stands still with Reduce Motion.
struct AnimatedMonster: View {
    let mood: HealthMood
    var pixel: CGFloat = Theme.unit
    var color: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.standsStill) private var standsStill

    var body: some View {
        let poses = mood.poses, color = color ?? mood.color
        Group {
            if reduceMotion || standsStill {
                SpriteView(sprite: poses[0].sprite, pixel: pixel, color: color)
            } else {
                FlipBook(frames: poses.map { FlipBook.Frame(sprite: $0.sprite, pixel: pixel, color: color, x: CGFloat($0.x) * pixel, y: CGFloat($0.y) * pixel) }, seconds: mood.seconds)
                    .frame(width: CGFloat(poses[0].sprite.width) * pixel, height: CGFloat(poses[0].sprite.height) * pixel)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A block that blinks between two colours.
struct BlinkingBlock: View {
    var on: Color
    var off: Color = .clear
    var seconds = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.standsStill) private var standsStill

    var body: some View {
        Group {
            if reduceMotion || standsStill {
                Rectangle().fill(on)
            } else {
                FlipBook(frames: [.init(color: on), .init(color: off)], seconds: seconds)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small blinking square in a corner: something new is behind this button.
struct NewsDot: View {
    var body: some View {
        BlinkingBlock(on: Theme.safe, off: Theme.safe.opacity(0.35), seconds: 0.6)
            .frame(width: 10, height: 10)
            .padding(2)
            .background(Theme.background)
    }
}

extension EnvironmentValues {
    /// For design snapshots, which draw SwiftUI only.
    var standsStill: Bool {
        get { self[StandsStillKey.self] }
        set { self[StandsStillKey.self] = newValue }
    }
}

private struct StandsStillKey: EnvironmentKey {
    static let defaultValue = false
}

/// Shows frames one after another, for ever. The window server turns the pages: an animation
/// driven by SwiftUI would go through the whole window's views for every frame, and an app
/// that measures what others cost should cost nothing itself.
struct FlipBook: NSViewRepresentable {
    struct Frame: Equatable {
        /// Nil fills the whole area.
        var sprite: Sprite?
        /// Points per sprite pixel.
        var pixel: CGFloat = 1
        var color: Color
        var x: CGFloat = 0
        var y: CGFloat = 0
    }

    let frames: [Frame]
    let seconds: Double

    func makeNSView(context: Context) -> PageView { PageView() }
    func updateNSView(_ view: PageView, context: Context) { view.show(frames, seconds: seconds) }

    final class PageView: NSView {
        let page = CALayer()
        private var shown: (frames: [Frame], seconds: Double)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(page)
            page.magnificationFilter = .nearest
            page.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        }

        required init?(coder: NSCoder) { nil }

        /// Lets clicks through to the button it decorates.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            page.frame = bounds
        }

        /// Layers lose their animations when they leave a window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let shown { animate(shown.frames, shown.seconds) }
        }

        func show(_ frames: [Frame], seconds: Double) {
            if let shown, shown.frames == frames, shown.seconds == seconds { return }
            shown = (frames, seconds)
            animate(frames, seconds)
        }

        private func animate(_ frames: [Frame], _ seconds: Double) {
            page.removeAllAnimations()
            guard let first = frames.first else { return }
            let times = (0...frames.count).map { NSNumber(value: Double($0) / Double(frames.count)) }
            func flip(_ key: String, _ values: [Any]) {
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = values
                animation.keyTimes = times
                animation.calculationMode = .discrete
                animation.duration = seconds * Double(frames.count)
                animation.repeatCount = .infinity
                animation.isRemovedOnCompletion = false
                page.add(animation, forKey: key)
            }
            if first.sprite != nil {
                let images = frames.compactMap { frame in
                    frame.sprite?.image(pixel: frame.pixel * 2, color: NSColor(frame.color)).cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
                page.backgroundColor = nil
                page.contents = images.first
                flip("contents", images)
                if frames.contains(where: { $0.x != 0 || $0.y != 0 }) {
                    flip("transform.translation.x", frames.map { NSNumber(value: Double($0.x)) })
                    flip("transform.translation.y", frames.map { NSNumber(value: -Double($0.y)) })
                }
            } else {
                page.contents = nil
                page.backgroundColor = NSColor(first.color).cgColor
                flip("backgroundColor", frames.map { NSColor($0.color).cgColor })
            }
        }
    }
}
