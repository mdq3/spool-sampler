import SwiftUI

/// Rotary knob: drag vertically to change, double-tap to reset.
/// Shows a bead for the live (post-modulation) value while the knob is held, when modulation moves
/// it away from the set value, or always when `alwaysShowBead` is set (e.g. pan).
struct Knob: View {
    let spec: ParamSpec
    let value: Float
    let effective: Float?
    let accent: Color
    let label: String
    let valueText: String
    var size: CGFloat = 62
    var alwaysShowBead = false
    let onChange: (Float) -> Void

    /// Normalized value when the current drag began; nil when the knob isn't held. A gesture state
    /// so it also resets when the drag is cancelled (e.g. taken over by a scroll).
    @GestureState private var dragStartNorm: Float?

    private static let startAngle = 135.0
    private static let sweep = 270.0
    private static let dragRange: Float = 220 // points for full travel

    var body: some View {
        let norm = spec.toNorm(value)
        let effNorm = effective.map { spec.toNorm($0) }
        VStack(spacing: 4) {
            ZStack {
                arc(from: 0, to: 1)
                    .stroke(Theme.line, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                valueArc(norm: norm)
                    .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                if dragStartNorm != nil || alwaysShowBead {
                    modDot(norm: effNorm ?? norm)
                } else if let effNorm, abs(effNorm - norm) > 0.004 {
                    modDot(norm: effNorm)
                }
                Text(valueText)
                    .font(Theme.mono(10))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, size * 0.16)
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            // High priority so a drag that starts on the knob turns it instead of scrolling the page.
            .highPriorityGesture(drag(currentNorm: norm))
            .onTapGesture(count: 2) { onChange(spec.defaultValue) }

            Text(label)
                .font(Theme.mono(9, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
        }
        .accessibilityElement()
        .accessibilityLabel(spec.name)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            let step: Float = spec.isDiscrete ? 1 / max(1, spec.maxValue - spec.minValue) : 0.05
            let n = norm + (direction == .increment ? step : -step)
            onChange(spec.fromNorm(min(1, max(0, n))))
        }
    }

    private func drag(currentNorm: Float) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($dragStartNorm) { g, start, _ in
                if start == nil { start = currentNorm }
                let delta = Float(-g.translation.height + g.translation.width * 0.3) / Self.dragRange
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

    private func modDot(norm: Float) -> some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height) / 2 - 2
            let a = angle(norm).radians
            Circle()
                .fill(Color.white)
                .frame(width: 7, height: 7)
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
