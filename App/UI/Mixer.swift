import SamplerCore
import SwiftUI

/// One strip per track on the MIX page: a level fader beside the track's output meter, mute / solo
/// buttons and the EQ button (opens the track's EQ panel), then pan and drive below (the reverb/delay sends are on the REVERB / DELAY tab). A fifth strip holds the master
/// level and, under it, the input monitor.
struct Mixer: View {
    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { track in
                MixerStrip(track: track)
                divider
            }
            MasterStrip()
        }
        // The rules take the strips' height rather than the page's.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The rule between two strips, as tall as their contents (inside their vertical padding).
    private var divider: some View {
        Rule(axis: .vertical).padding(.vertical, 8)
    }
}

/// The output strip: master fader beside the master meter, then the input monitor knob, laid
/// out like a track strip so its fader and knob line up with theirs.
private struct MasterStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let color = Theme.global
        VStack(spacing: 14) {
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
                    .frame(width: 24)
                VerticalLevelMeter(level: model.masterPeak, color: color)
                    .frame(width: 8)
            }
            .frame(height: 120)
            .accessibilityElement(children: .contain)
            Text(model.display(SC_G_MASTER, model.value(SC_G_MASTER)))
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            // Lines the monitor knob up with pan (under mute / solo and EQ).
            Color.clear.frame(height: MuteSoloButtons.height + EQButton.height + 14)
            knob(SC_G_MONITOR, color: color)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func knob(_ p: SCParamID, color: Color) -> some View {
        let spec = model.spec(p)
        let value = model.value(p)
        return Knob(spec: spec,
                    value: value,
                    effective: nil,
                    accent: color,
                    label: spec.shortName,
                    valueText: model.display(p, value),
                    size: 58) { model.set(p, $0) }
    }
}

private struct MixerStrip: View {
    @Environment(AppModel.self) private var model
    let track: Int

    var body: some View {
        // Silenced by its own mute or by another track's solo: the fader and meter turn a faded grey.
        let silenced = !model.isAudible(track: track)
        let color = silenced ? Theme.dim : Theme.tracks[track]
        VStack(spacing: 14) {
            Text("T\(track + 1)")
                .font(Theme.mono(13, weight: .bold))
                .foregroundStyle(model.selectedTrack == track ? Theme.ui : Theme.dim)
                .frame(maxWidth: .infinity, minHeight: 20)
                .accessibilityLabel("Track \(track + 1)")

            HStack(alignment: .bottom, spacing: 6) {
                Fader(spec: model.spec(SC_P_LEVEL),
                      value: model.value(SC_P_LEVEL, track: track),
                      effective: model.effectiveValue(SC_P_LEVEL, track: track),
                      accent: color) { model.set(SC_P_LEVEL, $0, track: track) }
                    .frame(width: 24)
                VerticalLevelMeter(level: model.states[track].peak, color: color)
                    .frame(width: 8)
            }
            .frame(height: 120)
            // Flattened first so the fader cap stays opaque over its fill instead of each layer fading separately.
            .compositingGroup()
            .opacity(silenced ? 0.15 : 1)
            .accessibilityElement(children: .contain)
            Text(model.display(SC_P_LEVEL, model.value(SC_P_LEVEL, track: track)))
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            MuteSoloButtons(track: track)
            EQButton(track: track)
            knob(SC_P_PAN)
            knob(SC_P_DRIVE)
        }
        .padding(.horizontal, 2)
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
                    size: 58) { model.set(p, $0, track: track) }
    }
}

/// A track's MUTE and SOLO toggles, side by side: mute lights warm sand, solo the track colour.
/// Solo is exclusive, and mute and solo cancel each other (see `AppModel.toggleSolo` / `toggleMute`).
private struct MuteSoloButtons: View {
    @Environment(AppModel.self) private var model
    let track: Int

    static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            button(SC_P_MUTE, "M", lit: Theme.transportLit, onLit: Theme.onTransportLit)
            button(SC_P_SOLO, "S", lit: Theme.tracks[track], onLit: Theme.onAccent)
        }
        .frame(height: Self.height)
    }

    private func button(_ p: SCParamID, _ title: String, lit: Color, onLit: Color) -> some View {
        let on = model.value(p, track: track) > 0.5
        return Button {
            if p == SC_P_SOLO { model.toggleSolo(track: track) } else { model.toggleMute(track: track) }
        } label: {
            Text(title)
                .font(Theme.mono(11, weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(on ? onLit : Theme.dim)
                .background(on ? lit : Theme.panel, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Track \(track + 1) \(model.spec(p).name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Opens the track's EQ panel, and previews it: the EQ's curve (white while it is on, grey while it is off) over a
/// live spectrum of what comes out of it, with the EQ label lit in the track colour while it is on.
private struct EQButton: View {
    @Environment(AppModel.self) private var model
    let track: Int

    static let height: CGFloat = 52
    /// The curve's points, log spaced over 20 Hz – 20 kHz as on the EQ panel's graph.
    private static let frequencies: [Float] = (0..<48).map {
        EQAnalyzer.minHz * pow(EQAnalyzer.maxHz / EQAnalyzer.minHz, Float($0) / 47)
    }
    /// ±this many dB fill the preview's height.
    private static let rangeDB: Float = 18

    var body: some View {
        let on = model.value(SC_P_EQ_ON, track: track) > 0.5
        let color = Theme.tracks[track]
        let curve = model.eqPreview(track: track, hz: Self.frequencies)
        let spectrum = model.mixSpectra[track]
        Button {
            model.showEQ(track: track)
        } label: {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let mid = size.height / 2, span = size.height / 2 - 4
                    // What comes out of the EQ, under its curve (scaled as on the EQ panel's graph).
                    let freqs = EQAnalyzer.frequencies
                    if spectrum.count == freqs.count {
                        let r = EQGraph.spectrumRange, octaves = log2(EQAnalyzer.maxHz / EQAnalyzer.minHz)
                        var area = Path()
                        area.move(to: CGPoint(x: 0, y: size.height))
                        for (f, db) in zip(freqs, spectrum) {
                            let n = (max(r.lowerBound, min(r.upperBound, db)) - r.lowerBound) / (r.upperBound - r.lowerBound)
                            area.addLine(to: CGPoint(x: CGFloat(log2(f / EQAnalyzer.minHz) / octaves) * size.width,
                                                     y: size.height * (1 - CGFloat(n))))
                        }
                        area.addLine(to: CGPoint(x: size.width, y: size.height))
                        area.closeSubpath()
                        ctx.fill(area, with: .color(color.opacity(on ? 0.4 : 0.2)))
                    }
                    var zero = Path()
                    zero.move(to: CGPoint(x: 0, y: mid))
                    zero.addLine(to: CGPoint(x: size.width, y: mid))
                    ctx.stroke(zero, with: .color(Theme.line), lineWidth: 0.5)
                    var line = Path()
                    for (i, db) in curve.enumerated() {
                        let clamped = max(-Self.rangeDB, min(Self.rangeDB, db))
                        let p = CGPoint(x: CGFloat(i) / CGFloat(curve.count - 1) * size.width,
                                        y: mid - CGFloat(clamped / Self.rangeDB) * span)
                        if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                    }
                    ctx.stroke(line, with: .color(on ? Theme.text : Theme.dim.opacity(0.6)),
                               style: StrokeStyle(lineWidth: on ? 1.5 : 1, lineCap: .round, lineJoin: .round))
                }
                Text("EQ")
                    .font(Theme.mono(8, weight: .bold))
                    .foregroundStyle(on ? Theme.onAccent : Theme.dim)
                    .padding(.horizontal, 3)
                    .background(on ? color : .clear, in: RoundedRectangle(cornerRadius: 3))
                    .padding(3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 5))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .frame(height: Self.height)
        .accessibilityLabel("Track \(track + 1) EQ")
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// A vertical fader working in the param's normalized space. Drags are relative (no jump to the
/// touch point) and start from the set value; double tap resets. The handle and fill show the live
/// (post-modulation) value, so an LFO on the param moves the handle.
struct Fader: View {
    let spec: ParamSpec
    let value: Float
    let effective: Float?
    let accent: Color
    let onChange: (Float) -> Void

    /// Normalized value when the current drag began; a gesture state so a cancelled drag (taken over by a scroll)
    /// doesn't leave it behind for the next one, as in `Knob`.
    @GestureState private var dragStartNorm: Float?

    var body: some View {
        let norm = CGFloat(spec.toNorm(value))
        let shown = effective.map { CGFloat(spec.toNorm($0)) } ?? norm
        GeometryReader { geo in
            let h = geo.size.height, w = geo.size.width
            let thumbH: CGFloat = 16
            let trackW: CGFloat = 7
            let travel = h - thumbH
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.line).frame(width: trackW)
                // The fill shows what's heard (moved by LFOs); the thumb stays at the setting.
                Capsule().fill(accent).frame(width: trackW, height: thumbH / 2 + travel * shown)
                // Solid cap in the track colour with a dark grip line across its centre.
                RoundedRectangle(cornerRadius: 3)
                    .fill(accent)
                    .frame(width: w, height: thumbH)
                    .overlay(Rectangle().fill(Color.black.opacity(0.45)).frame(width: w - 8, height: 2))
                    .offset(y: -travel * norm)
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            // High priority so a drag on the fader moves it instead of scrolling the page.
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .updating($dragStartNorm) { g, start, _ in
                        if start == nil { start = Float(norm) }
                        let n = (start ?? Float(norm)) - Float(g.translation.height / max(1, travel))
                        onChange(spec.fromNorm(min(1, max(0, n))))
                    }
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
