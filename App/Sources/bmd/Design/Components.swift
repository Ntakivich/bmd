import SwiftUI

/// A hard-edged box: flat fill, pixel-wide border, no rounding.
struct PixelBox: ViewModifier {
    var fill: Color = Theme.panel
    var border: Color = Theme.line
    var padding: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(fill)
            .overlay(Rectangle().strokeBorder(border, lineWidth: Theme.unit))
    }
}

extension View {
    func pixelBox(fill: Color = Theme.panel, border: Color = Theme.line, padding: CGFloat = 12) -> some View {
        modifier(PixelBox(fill: fill, border: border, padding: padding))
    }
}

/// The app's button: a slab with a hard drop shadow that it sinks into when pressed.
struct PixelButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    private var tint: Color {
        switch kind {
        case .primary: Theme.accent
        case .secondary: Theme.text
        case .danger: Theme.danger
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let depth: CGFloat = configuration.isPressed ? 0 : Theme.unit * 2
        // Disabled is drawn dim, not in the line colour, which is nearly invisible on the panels.
        let color = isEnabled ? tint : Theme.dim.opacity(0.7)
        configuration.label
            .font(Theme.display(8))
            .foregroundStyle(kind == .primary && isEnabled ? Theme.background : color)
            .padding(.horizontal, compact ? 10 : 16)
            .padding(.vertical, compact ? 8 : 12)
            .background(kind == .primary && isEnabled ? color : Theme.panel)
            .overlay(Rectangle().strokeBorder(color, lineWidth: Theme.unit))
            .background(Rectangle().fill(color.opacity(0.45)).offset(x: depth, y: depth))
            .offset(x: Theme.unit * 2 - depth, y: Theme.unit * 2 - depth)
            .padding(.trailing, Theme.unit * 2)
            .padding(.bottom, Theme.unit * 2)
            .contentShape(Rectangle())
    }
}

/// A small coloured tag such as SAFE or ATTENTION.
struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(Theme.display(8))
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(color)
            .fixedSize()
    }
}

/// A toggle chip used for filters and duration choices.
struct Chip: View {
    let title: String
    let isOn: Bool
    var color: Color = Theme.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.display(8))
                .foregroundStyle(isOn ? Theme.background : color)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(isOn ? color : Theme.background)
                .overlay(Rectangle().strokeBorder(color, lineWidth: Theme.unit))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A square pixel checkbox.
struct PixelCheckbox: View {
    let isOn: Bool
    var color: Color = Theme.text
    var isEnabled = true

    private static let mark = Sprite(rows: [
        "......X",
        ".....XX",
        "X...XX.",
        "XX.XX..",
        ".XXX...",
        "..X....",
    ])

    var body: some View {
        ZStack {
            Rectangle().strokeBorder(isEnabled ? color : Theme.line, lineWidth: Theme.unit)
            if isOn { SpriteView(sprite: Self.mark, pixel: Theme.unit, color: color) }
        }
        .frame(width: 22, height: 22)
        // The whole square is the target. Without this only the drawn pixels are clickable,
        // and an empty box is nothing but a thin outline.
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// A bar made of discrete blocks. `segments` are fractions of the whole, drawn left to right.
struct BlockBar: View {
    var segments: [(fraction: Double, color: Color)]
    var blocks = 32
    var height: CGFloat = 14

    var body: some View {
        Canvas { context, size in
            let gap: CGFloat = Theme.unit
            let width = (size.width - gap * CGFloat(blocks - 1)) / CGFloat(blocks)
            var filled: [Color] = []
            for segment in segments {
                let count = Int((segment.fraction * Double(blocks)).rounded())
                filled += Array(repeating: segment.color, count: max(0, count))
            }
            for index in 0..<blocks {
                let rect = CGRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: size.height)
                context.fill(Path(rect), with: .color(index < filled.count ? filled[index] : Theme.line))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A column chart drawn with stacked square blocks.
struct BlockChart: View {
    /// Values in 0...1.
    var values: [Double]
    /// The highest moment behind each value, drawn dimmer on top of it.
    var peaks: [Double] = []
    var color: Color
    /// Ten, so that a row is ten percent.
    var rows = 10
    /// Columns shown; longer series are folded down to this many.
    var columns = 40

    private func buckets(_ values: [Double], fold: (ArraySlice<Double>) -> Double) -> [Double] {
        guard !values.isEmpty else { return [] }
        // A short series is stretched across the full width instead of huddling on the left.
        guard values.count > columns else {
            return (0..<columns).map { values[$0 * values.count / columns] }
        }
        return (0..<columns).map { column in
            let start = column * values.count / columns
            let end = max(start + 1, (column + 1) * values.count / columns)
            return fold(values[start..<min(end, values.count)])
        }
    }

    private func height(_ value: Double) -> Int {
        let value = max(0, min(1, value))
        return max(value > 0 ? 1 : 0, Int((value * Double(rows)).rounded()))
    }

    var body: some View {
        Canvas { context, size in
            // Without peaks of their own, the highest value stands for its column: when hunting
            // for trouble it matters more than the average.
            let data = buckets(values) { peaks.isEmpty ? $0.max() ?? 0 : $0.reduce(0, +) / Double($0.count) }
            let tops = buckets(peaks) { $0.max() ?? 0 }
            let gap: CGFloat = Theme.unit
            let cell = min((size.width - gap * CGFloat(columns - 1)) / CGFloat(columns), (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
            // A fill for each shade, not one per block: there are hundreds.
            var on = Path(), half = Path(), off = Path()
            for column in 0..<columns {
                let lit = column < data.count ? height(data[column]) : 0
                let top = column < tops.count ? height(tops[column]) : 0
                for row in 0..<rows {
                    let rect = CGRect(
                        x: CGFloat(column) * (cell + gap), y: size.height - CGFloat(row + 1) * cell - CGFloat(row) * gap,
                        width: cell, height: cell)
                    if row < lit { on.addRect(rect) } else if row < top { half.addRect(rect) } else { off.addRect(rect) }
                }
            }
            context.fill(off, with: .color(Theme.line.opacity(0.5)))
            context.fill(half, with: .color(color.opacity(0.45)))
            context.fill(on, with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// The "old spy movie" terminal: recent status lines and a blinking block cursor.
struct TerminalPane: View {
    var lines: [String]
    var isActive = true
    var visibleLines = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let shown = Array(lines.suffix(visibleLines))
            ForEach(Array(shown.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 0) {
                    Text(line)
                        .foregroundStyle(index == shown.count - 1 ? Theme.accent : Theme.dim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if index == shown.count - 1, isActive {
                        BlinkingBlock(on: Theme.accent).frame(width: 9, height: 16).padding(.leading, 4)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(Theme.body(18))
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CGFloat(visibleLines) * 21)
        .pixelBox(fill: Color.black, border: Theme.line)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lines.last ?? "")
    }
}
