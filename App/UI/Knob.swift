import SwiftUI

/// Rotary knob: drag vertically to change, double-tap to reset.
/// Always shows a bead at the live (post-modulation) value. Disabled: the arc and bead fade back, the centre text
/// stays legible, and it ignores input.
struct Knob: View {
    let spec: ParamSpec
    let value: Float
    let effective: Float?
    let accent: Color
    let label: String
    let valueText: String
    var size: CGFloat = 62
    var disabled = false
    /// Points of drag for the knob's full travel.
    var travel: Float = 220
    let onChange: (Float) -> Void

    /// Normalized value when the current drag began; nil when the knob isn't held. A gesture state
    /// so it also resets when the drag is cancelled (e.g. taken over by a scroll).
    @GestureState private var dragStartNorm: Float?

    private static let startAngle = 135.0
    private static let sweep = 270.0
    private static let beadSize: CGFloat = 7
    /// The bead's centre sits on the arc, this far inside the frame.
    private static let beadInset: CGFloat = 2
    /// How far the bead pokes out past the knob's frame (at 12 o'clock, out of the top). A knob at the top of a
    /// clipping container (a scroll view) needs this much room above it.
    static let beadOverhang: CGFloat = beadSize / 2 - beadInset

    var body: some View {
        let norm = spec.toNorm(value)
        let effNorm = effective.map { spec.toNorm($0) }
        VStack(spacing: 4) {
            ZStack {
                ZStack {
                    arc(from: 0, to: 1)
                        .stroke(Theme.line, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    // The arc shows what's heard (moved by LFOs); the bead stays at the setting.
                    valueArc(norm: effNorm ?? norm)
                        .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    bead(norm: norm)
                }
                // Flattened first so the bead stays opaque over the arc instead of each layer fading separately.
                .compositingGroup()
                .opacity(disabled ? 0.15 : 1)
                Text(valueText)
                    .font(Theme.Fonts.value)
                    .foregroundStyle(disabled ? Theme.dim : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, size * 0.16)
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .allowsHitTesting(!disabled)
            // High priority so a drag that starts on the knob turns it instead of scrolling the page.
            .highPriorityGesture(drag(currentNorm: norm))
            .onTapGesture(count: 2) { onChange(spec.defaultValue) }

            Text(label)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
        }
        .accessibilityElement()
        .accessibilityLabel(spec.name)
        .accessibilityValue(valueText)
        .accessibilityAddTraits(disabled ? .isStaticText : [])
        .accessibilityAdjustableAction { direction in
            guard !disabled else { return }
            let step: Float = spec.isDiscrete ? 1 / max(1, spec.maxValue - spec.minValue) : 0.05
            let n = norm + (direction == .increment ? step : -step)
            onChange(spec.fromNorm(min(1, max(0, n))))
        }
    }

    private func drag(currentNorm: Float) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($dragStartNorm) { g, start, _ in
                if start == nil { start = currentNorm }
                let delta = Float(-g.translation.height + g.translation.width * 0.3) / travel
                let n = min(1, max(0, (start ?? currentNorm) + delta))
                onChange(spec.fromNorm(n))
            }
    }

    private func angle(_ norm: Float) -> Angle {
        .degrees(Self.startAngle + Self.sweep * Double(norm))
    }

    private func arc(from a: Float, to b: Float) -> some Shape {
        ArcShape(start: angle(min(a, b)), end: angle(max(a, b)))
    }

    private func valueArc(norm: Float) -> some Shape {
        let origin: Float = spec.isBipolar ? spec.toNorm(0) : 0
        return arc(from: origin, to: norm)
    }

    private func bead(norm: Float) -> some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height) / 2 - Self.beadInset
            let a = angle(norm).radians
            Circle()
                .fill(Theme.text)
                .frame(width: Self.beadSize, height: Self.beadSize)
                .position(x: geo.size.width / 2 + r * cos(a), y: geo.size.height / 2 + r * sin(a))
        }
    }
}

private struct ArcShape: Shape {
    let start: Angle
    let end: Angle

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r = min(rect.width, rect.height) / 2 - 2
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: r, startAngle: start, endAngle: end, clockwise: false)
        return p
    }
}
