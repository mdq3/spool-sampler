import SamplerCore
import SwiftUI

/// The selected track's EQ, opened from its mixer strip's EQ button in place of the strips: a header (back to the
/// mixer, the track, the EQ's ON switch), the graph (drag a node to move it — up and down is a band's gain or a pass's
/// resonance —, pinch to set the picked node's Q, double tap a node to reset it), the node picker and the picked node's settings.
struct EQPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let track = model.selectedTrack
        let accent = Theme.tracks[track]
        let on = model.value(SC_P_EQ_ON) > 0.5
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                Text("T\(track + 1) EQ")
                    .font(Theme.mono(12, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(on ? Theme.text : Theme.dim)
                HStack {
                    Button {
                        model.showEQ(track: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 12, weight: .bold))
                            Text("MIXER")
                                .font(Theme.mono(10, weight: .semibold))
                        }
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Toggle("EQ", isOn: Binding(get: { on }, set: { model.set(SC_P_EQ_ON, $0 ? 1 : 0) }))
                        .toggleStyle(CellSwitchStyle(accent: accent))
                        .frame(width: 56, height: 34)
                }
            }
            EQGraph(accent: accent, on: on)
                .frame(height: 230)
            EQBandPicker(accent: accent)
            KnobGrid(params: model.eqBand.params)
                .id(model.eqBand) // each node's settings are their own controls
        }
    }
}

/// HP · 1 · 2 · 3 · LP: picks the node whose settings show under the graph (as tapping it on the graph does).
private struct EQBandPicker: View {
    @Environment(AppModel.self) private var model
    let accent: Color

    var body: some View {
        HStack(spacing: 6) {
            ForEach(EQBand.all) { band in
                let selected = model.eqBand == band
                Button {
                    model.eqBand = band
                } label: {
                    Text(band.title)
                        .font(Theme.mono(11, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .foregroundStyle(selected ? Theme.onAccent : Theme.dim)
                        .background(selected ? accent : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(EQGraph.accessibilityName(band))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// The EQ's response over 20 Hz – 20 kHz (log scale; ±18 dB), over a live spectrum of the track going into the EQ
/// (grey) and coming out of it (the track colour), with a node per band.
struct EQGraph: View {
    @Environment(AppModel.self) private var model
    let accent: Color
    let on: Bool

    static let maxDB: Float = 18
    /// The spectrum's range, bottom to top of the graph.
    static let spectrumRange: ClosedRange<Float> = -90 ... -6
    private static let nodeSize: CGFloat = 26
    /// How close a touch must start to a node to take it.
    private static let reach: CGFloat = 40
    /// Room above and below ±18 dB, so a node there stays inside the graph.
    private static let inset: CGFloat = 16

    /// A node being dragged: which, and its settings when the touch began.
    private struct Grab {
        let band: EQBand
        let freq: Float
        let gain: Float   // a band's gain; a pass's node level (its gain at the cutoff, set by its Q)
        let start: Date
    }

    @State private var grab: Grab?
    @State private var lastTap: (band: EQBand, at: Date)?
    @State private var pinchQ: Float?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let curves = model.eqCurves()
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(&ctx, size, curves) }
                ForEach(EQBand.all) { band in
                    node(band, in: size, curves)
                }
            }
            .contentShape(Rectangle())
            // High priority: a drag on the graph moves a node rather than the tray or its scroll view.
            .highPriorityGesture(drag(in: size, curves))
            .simultaneousGesture(pinch)
        }
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Geometry

    private func x(_ hz: Float, _ w: CGFloat) -> CGFloat {
        let n = log(max(EQAnalyzer.minHz, hz) / EQAnalyzer.minHz) / log(EQAnalyzer.maxHz / EQAnalyzer.minHz)
        return CGFloat(n) * w
    }

    private func y(_ db: Float, _ h: CGFloat) -> CGFloat {
        let mid = h / 2, span = h / 2 - Self.inset
        return mid - CGFloat(max(-Self.maxDB * 1.2, min(Self.maxDB * 1.2, db)) / Self.maxDB) * span
    }

    private func spectrumY(_ db: Float, _ h: CGFloat) -> CGFloat {
        let r = Self.spectrumRange
        let n = (max(r.lowerBound, min(r.upperBound, db)) - r.lowerBound) / (r.upperBound - r.lowerBound)
        return h * (1 - CGFloat(n))
    }

    /// Where a node sits: on its own stage's curve, at its frequency (a bell at its gain, a shelf half way, a pass at
    /// its gain at the cutoff, which is its Q: -3 dB when flat, above 0 when resonant). A switched-off pass sits where
    /// it would be, so it doesn't jump when it is first dragged in.
    static func passDB(q: Float) -> Float { 20 * log10(max(0.01, q)) }

    private func position(_ band: EQBand, _ size: CGSize, _ curves: Curves) -> CGPoint {
        let hz = model.value(band.freqParam)
        let db = band.isPass ? Self.passDB(q: model.value(band.qParam!))
            : curves.stages.indices.contains(band.rawValue) ? stageDB(curves.stages[band.rawValue], at: hz) : 0
        return CGPoint(x: x(hz, size.width), y: y(db, size.height))
    }

    typealias Curves = (total: [Float], stages: [[Float]])

    /// A curve's gain at a frequency, between its points (on the log scale they are spaced on).
    private func stageDB(_ curve: [Float], at hz: Float) -> Float {
        let freqs = EQAnalyzer.frequencies
        guard curve.count == freqs.count else { return 0 }
        let n = log(max(EQAnalyzer.minHz, hz) / EQAnalyzer.minHz) / log(EQAnalyzer.maxHz / EQAnalyzer.minHz)
        let pos = min(Float(freqs.count - 1), max(0, n * Float(freqs.count - 1)))
        let i = min(freqs.count - 2, Int(pos)), t = pos - Float(i)
        return curve[i] * (1 - t) + curve[i + 1] * t
    }

    // MARK: - Drawing

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ curves: Curves) {
        let w = size.width, h = size.height
        // Grid: decades bold, the rest faint; 0 dB bold, every 6 dB faint.
        for hz: Float in [20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000,
                          4000, 5000, 6000, 7000, 8000, 9000, 10000, 20000] {
            let decade = [100, 1000, 10000].contains(hz)
            var p = Path()
            p.move(to: CGPoint(x: x(hz, w), y: 0))
            p.addLine(to: CGPoint(x: x(hz, w), y: h))
            ctx.stroke(p, with: .color(Theme.line.opacity(decade ? 0.9 : 0.35)), lineWidth: 1)
        }
        for db in stride(from: -Self.maxDB, through: Self.maxDB, by: 6) {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: y(db, h)))
            p.addLine(to: CGPoint(x: w, y: y(db, h)))
            ctx.stroke(p, with: .color(Theme.line.opacity(db == 0 ? 0.9 : 0.35)), lineWidth: 1)
        }
        for (hz, label) in [(50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"),
                            (5000, "5k"), (10000, "10k")] as [(Float, String)] {
            ctx.draw(Text(label).font(Theme.mono(8)).foregroundStyle(Theme.dim),
                     at: CGPoint(x: x(hz, w) + 2, y: h - 4), anchor: .bottomLeading)
        }
        for db in [12, 6, -6, -12] as [Float] {
            ctx.draw(Text(String(format: "%+.0f", db)).font(Theme.mono(8)).foregroundStyle(Theme.dim),
                     at: CGPoint(x: w - 4, y: y(db, h)), anchor: .trailing)
        }

        // Live spectrum: into the EQ, then out of it over it.
        let freqs = EQAnalyzer.frequencies
        func area(_ levels: [Float]) -> Path {
            var p = Path()
            guard levels.count == freqs.count else { return p }
            p.move(to: CGPoint(x: 0, y: h))
            for (f, db) in zip(freqs, levels) { p.addLine(to: CGPoint(x: x(f, w), y: spectrumY(db, h))) }
            p.addLine(to: CGPoint(x: w, y: h))
            p.closeSubpath()
            return p
        }
        let spectrum = model.eqSpectrum
        ctx.fill(area(spectrum.pre), with: .color(Theme.dim.opacity(0.22)))
        ctx.fill(area(spectrum.post), with: .color(accent.opacity(on ? 0.32 : 0.12)))

        // Each stage's own curve, filled to the 0 dB line (the picked one stands out), then the whole EQ over them.
        func path(_ curve: [Float]) -> Path {
            var p = Path()
            for (i, (f, db)) in zip(freqs, curve).enumerated() {
                let pt = CGPoint(x: x(f, w), y: y(db, h))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            return p
        }
        func filled(_ line: Path) -> Path {
            var fill = line
            fill.addLine(to: CGPoint(x: w, y: y(0, h)))
            fill.addLine(to: CGPoint(x: 0, y: y(0, h)))
            fill.closeSubpath()
            return fill
        }
        for band in EQBand.all where curves.stages.indices.contains(band.rawValue) {
            let curve = curves.stages[band.rawValue]
            guard curve.count == freqs.count, curve.contains(where: { abs($0) > 0.05 }) else { continue }
            let picked = model.eqBand == band
            let line = path(curve)
            // Off: still there to set up, in grey.
            let tint = on ? (picked ? accent : Theme.text) : Theme.dim
            ctx.fill(filled(line), with: .color(tint.opacity(picked ? (on ? 0.26 : 0.16) : 0.07)))
            ctx.stroke(line, with: .color(tint.opacity(picked ? (on ? 0.8 : 0.6) : 0.25)), lineWidth: 1)
        }
        guard curves.total.count == freqs.count else { return }
        ctx.stroke(path(curves.total), with: .color(Theme.text.opacity(0.9)),
                   style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }

    private func node(_ band: EQBand, in size: CGSize, _ curves: Curves) -> some View {
        let selected = model.eqBand == band
        let p = position(band, size, curves)
        return Text(band.title)
            .font(Theme.mono(band.title.count > 1 ? 9 : 11, weight: .bold))
            .foregroundStyle(selected ? Theme.onAccent : Theme.text)
            .frame(width: Self.nodeSize, height: Self.nodeSize)
            .background(Circle().fill(selected ? (on ? accent : Theme.dim) : Theme.panelHi))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .opacity(on ? 1 : 0.6)
            .position(x: min(max(p.x, Self.nodeSize / 2), size.width - Self.nodeSize / 2), y: p.y)
            .allowsHitTesting(false) // the graph's own drag picks the node
            .accessibilityElement()
            .accessibilityLabel(Self.accessibilityName(band))
            .accessibilityValue(band.params.prefix(2).map { model.display($0, model.value($0)) }.joined(separator: ", "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.eqBand = band }
    }

    static func accessibilityName(_ band: EQBand) -> String {
        switch band {
        case .highPass: "High pass"
        case .lowPass: "Low pass"
        default: "Band \(band.rawValue)"
        }
    }

    // MARK: - Gestures

    /// The node nearest a point, if it is within reach (the picked one wins a tie, so stacked nodes stay reachable).
    private func nearest(_ pt: CGPoint, _ size: CGSize, _ curves: Curves) -> EQBand? {
        let dist = { (b: EQBand) -> CGFloat in
            let p = position(b, size, curves)
            return hypot(min(max(p.x, Self.nodeSize / 2), size.width - Self.nodeSize / 2) - pt.x, p.y - pt.y)
        }
        let best = EQBand.all.min { dist($0) < dist($1) }
        guard let best, dist(best) <= Self.reach else { return nil }
        return dist(model.eqBand) <= dist(best) + 1 ? model.eqBand : best
    }

    /// Drag a node (relative to where it was: no jump to the finger): sideways is frequency (log), up and down is a
    /// band's gain. A tap picks it; a double tap resets its gain (a pass switches off).
    private func drag(in size: CGSize, _ curves: Curves) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if grab == nil {
                    guard let band = nearest(g.startLocation, size, curves) else { return }
                    model.eqBand = band
                    grab = Grab(band: band, freq: model.value(band.freqParam),
                                gain: band.gainParam.map { model.value($0) }
                                    ?? Self.passDB(q: model.value(band.qParam!)), start: Date())
                }
                guard let grab, pinchQ == nil, hypot(g.translation.width, g.translation.height) > 3 else { return }
                let octaves = Float(g.translation.width / max(1, size.width)) * log2(EQAnalyzer.maxHz / EQAnalyzer.minHz)
                model.set(grab.band.freqParam, grab.freq * pow(2, octaves))
                if let gain = grab.band.gainParam {
                    // A shelf's node sits half way up it: twice the gain keeps the node under the finger.
                    let shelf = grab.band.shapeParam.map { model.value($0) > 0.5 } ?? false
                    let span = Float(size.height / 2 - Self.inset)
                    model.set(gain, grab.gain - Float(g.translation.height) / span * Self.maxDB * (shelf ? 2 : 1))
                } else if let q = grab.band.qParam {
                    // A pass: up and down is its resonance, read off the node's level (its gain at the cutoff is Q).
                    let span = Float(size.height / 2 - Self.inset)
                    let db = grab.gain - Float(g.translation.height) / span * Self.maxDB
                    let spec = model.spec(q)
                    model.set(q, min(spec.maxValue, max(spec.minValue, pow(10, db / 20))))
                }
            }
            .onEnded { g in
                defer { grab = nil }
                guard let grab, hypot(g.translation.width, g.translation.height) <= 3,
                      Date().timeIntervalSince(grab.start) < 0.3 else { return }
                if let last = lastTap, last.band == grab.band, Date().timeIntervalSince(last.at) < 0.35 {
                    reset(grab.band)
                    lastTap = nil
                } else {
                    lastTap = (grab.band, Date())
                }
            }
    }

    /// Pinch: the picked band's Q (spread the fingers for a wider band).
    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { g in
                guard let q = model.eqBand.qParam else { return }
                if pinchQ == nil { pinchQ = model.value(q) }
                model.set(q, (pinchQ ?? 1) / Float(g.magnification))
            }
            .onEnded { _ in pinchQ = nil }
    }

    private func reset(_ band: EQBand) {
        if let gain = band.gainParam {
            model.set(gain, 0)
        } else {
            model.set(band.freqParam, band == .highPass ? model.spec(band.freqParam).minValue
                                                        : model.spec(band.freqParam).maxValue)
            if let q = band.qParam { model.set(q, model.spec(q).defaultValue) }
        }
    }
}
