import SamplerCore
import SwiftUI

/// One strip per track on the MIX page: a level fader beside the track's output meter, then
/// pan, drive and the sends to the shared delay and reverb below. A fifth strip holds the master
/// level and, under it, the input monitor.
struct Mixer: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { MixerStrip(track: $0) }
            MasterStrip()
        }
    }
}

/// The output strip: master fader beside the master meter, then the input monitor knob, laid
/// out like a track strip so its fader and knob line up with theirs.
private struct MasterStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let color = Theme.global
        VStack(spacing: 8) {
            Text("M")
                .font(Theme.mono(13, weight: .bold))
                .foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity, minHeight: 20)
                .accessibilityLabel("Master")

            HStack(alignment: .bottom, spacing: 6) {
                Fader(spec: model.spec(SC_G_MASTER),
                      value: model.value(SC_G_MASTER),
                      effective: nil,
                      accent: color) { model.set(SC_G_MASTER, $0) }
                    .frame(width: 22)
                VerticalLevelMeter(level: model.masterPeak, color: color)
                    .frame(width: 5)
            }
            .frame(height: 120)
            .accessibilityElement(children: .contain)
            Text(model.display(SC_G_MASTER, model.value(SC_G_MASTER)))
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            let spec = model.spec(SC_G_MONITOR)
            let value = model.value(SC_G_MONITOR)
            Knob(spec: spec,
                 value: value,
                 effective: nil,
                 accent: color,
                 label: spec.shortName,
                 valueText: model.display(SC_G_MONITOR, value),
                 size: 46,
                 alwaysShowBead: spec.restsAtCentre) { model.set(SC_G_MONITOR, $0) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }
}

private struct MixerStrip: View {
    @Environment(AppModel.self) private var model
    let track: Int

    var body: some View {
        let color = Theme.tracks[track]
        VStack(spacing: 8) {
            Text("\(track + 1)")
                .font(Theme.mono(13, weight: .bold))
                .foregroundStyle(model.selectedTrack == track ? Theme.ui : Theme.dim)
                .frame(maxWidth: .infinity, minHeight: 20)
                .accessibilityLabel("Track \(track + 1)")

            HStack(alignment: .bottom, spacing: 6) {
                Fader(spec: model.spec(SC_P_LEVEL),
                      value: model.value(SC_P_LEVEL, track: track),
                      effective: model.effectiveValue(SC_P_LEVEL, track: track),
                      accent: color) { model.set(SC_P_LEVEL, $0, track: track) }
                    .frame(width: 22)
                VerticalLevelMeter(level: model.states[track].peak, color: color)
                    .frame(width: 5)
            }
            .frame(height: 120)
            .accessibilityElement(children: .contain)
            Text(model.display(SC_P_LEVEL, model.value(SC_P_LEVEL, track: track)))
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            knob(SC_P_PAN)
            knob(SC_P_DRIVE)
            knob(SC_P_SEND_DELAY)
            knob(SC_P_SEND_REVERB)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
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
                    alwaysShowBead: spec.restsAtCentre) { model.set(p, $0, track: track) }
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
                        .fill(Theme.text)
                        .frame(width: 7, height: 7)
                        .offset(y: -(thumbH / 2 - 3.5 + travel * effNorm))
                }
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.thumb)
                    .strokeBorder(Theme.line, lineWidth: 0.5)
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
