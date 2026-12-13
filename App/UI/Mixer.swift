import SamplerCore
import SwiftUI

/// One strip per track on the MIX page: drive on top, a level fader beside the track's output
/// meter, pan below.
struct Mixer: View {
    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { MixerStrip(track: $0) }
        }
    }
}

private struct MixerStrip: View {
    @Environment(AppModel.self) private var model
    let track: Int

    var body: some View {
        let color = Theme.tracks[track]
        let selected = model.selectedTrack == track
        VStack(spacing: 8) {
            Button {
                model.selectedTrack = track
            } label: {
                Text("\(track + 1)")
                    .font(Theme.mono(13, weight: .bold))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, minHeight: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select track \(track + 1)")

            knob(SC_P_DRIVE)
            HStack(alignment: .bottom, spacing: 6) {
                Fader(spec: model.spec(SC_P_LEVEL),
                      value: model.value(SC_P_LEVEL, track: track),
                      effective: model.effectiveValue(SC_P_LEVEL, track: track),
                      accent: color) { model.set(SC_P_LEVEL, $0, track: track) }
                    .frame(width: 22)
                VerticalLevelMeter(level: model.states[track].peak, color: color)
                    .frame(width: 5)
            }
            .frame(height: 150)
            .accessibilityElement(children: .contain)
            Text(model.display(SC_P_LEVEL, model.value(SC_P_LEVEL, track: track)))
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            knob(SC_P_PAN)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? color : .clear, lineWidth: 1))
    }

    private func knob(_ p: SCParamID) -> some View {
        let spec = model.spec(p)
        let value = model.value(p, track: track)
        return Knob(spec: spec,
                    value: value,
                    effective: spec.isModulatable ? model.effectiveValue(p, track: track) : nil,
                    accent: Theme.tracks[track],
                    label: spec.shortName,
                    valueText: model.display(p, value),
                    size: 46,
                    alwaysShowBead: p == SC_P_PAN) { model.set(p, $0, track: track) }
    }
}

/// A vertical fader working in the param's normalized space. Drags are relative (no jump to the
/// touch point); double tap resets. A white tick shows the modulated value when it differs.
struct Fader: View {
    let spec: ParamSpec
    let value: Float
    let effective: Float?
    let accent: Color
    let onChange: (Float) -> Void

    @State private var dragStartNorm: Float?

    var body: some View {
        let norm = CGFloat(spec.toNorm(value))
        let effNorm = effective.map { CGFloat(spec.toNorm($0)) }
        GeometryReader { geo in
            let h = geo.size.height, w = geo.size.width
            let thumbH: CGFloat = 10
            let travel = h - thumbH
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.line).frame(width: 4)
                Capsule().fill(accent).frame(width: 4, height: thumbH / 2 + travel * norm)
                if let effNorm, abs(effNorm - norm) > 0.004 {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                        .offset(y: -(thumbH / 2 - 3.5 + travel * effNorm))
                }
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.global)
                    .frame(width: w, height: thumbH)
                    .overlay(Rectangle().fill(accent).frame(height: 2))
                    .offset(y: -travel * norm)
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            // High priority so a drag on the fader moves it instead of scrolling the page.
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { g in
                        if dragStartNorm == nil { dragStartNorm = Float(norm) }
                        let n = (dragStartNorm ?? Float(norm)) - Float(g.translation.height / max(1, travel))
                        onChange(spec.fromNorm(min(1, max(0, n))))
                    }
                    .onEnded { _ in dragStartNorm = nil }
            )
            .onTapGesture(count: 2) { onChange(spec.defaultValue) }
        }
        .accessibilityElement()
        .accessibilityLabel(spec.name)
        .accessibilityValue(spec.format(value))
        .accessibilityAdjustableAction { direction in
            let n = Float(norm) + (direction == .increment ? 0.05 : -0.05)
            onChange(spec.fromNorm(min(1, max(0, n))))
        }
    }
}

/// Vertical counterpart of `LevelMeter` (same sqrt scale, red near full scale).
struct VerticalLevelMeter: View {
    let level: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.line)
                Capsule()
                    .fill(level > 0.95 ? Theme.record : color)
                    .frame(height: geo.size.height * CGFloat(min(1, sqrt(max(0, level)))))
            }
        }
    }
}
