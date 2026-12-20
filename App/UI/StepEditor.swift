import PlatformUI
import SamplerCore
import SwiftUI

/// A sequence slot's eight steps, drawn as bars up or down from a centre line. A drag edits the bar it starts on (the
/// finger sets its height, however far it strays sideways), lit as the app's accent while held; double tap a bar to
/// set it back to 0. The step playing is lit. Aimed at a pitch (semitones), bars snap to whole semitones of
/// what DEPTH lets them reach, with a line at each octave. Laid out with the slot's other controls by
/// `SequenceControls`.
struct StepEditor: View {
    @Environment(AppModel.self) private var model
    let slot: Int
    /// The step being edited: the bar the drag started on; nil when not editing.
    @State private var editing: Int?

    static let height: CGFloat = 190
    private static let inset: CGFloat = 6
    private static let gap: CGFloat = 3

    var body: some View {
        let params = AppModel.seqStepParams(slot: slot)
        let values = params.map { model.value($0) }
        let semitone = model.seqSemitone(slot: slot)
        let playing = model.selected.modSteps[slot]
        let accent = Theme.tracks[model.selectedTrack]
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Theme.Radius.block).fill(Theme.panel)
                grid(size: size, semitone: semitone)
                ForEach(0..<params.count, id: \.self) { k in
                    bar(k, value: values[k], size: size, count: params.count,
                        fill: k == editing ? Theme.ui : k == playing ? accent : accent.opacity(0.55),
                        lit: k == playing || k == editing)
                }
                glide(values: values, size: size)
            }
            .contentShape(Rectangle())
            .pointerCursor(.upDown)
            .gesture(edit(size: size, count: params.count, semitone: semitone))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { g in
                model.set(params[index(at: g.location.x, width: size.width, count: params.count)], 0)
            })
        }
        .opacity(model.lfoIsOn(slot: slot) ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Steps")
        .accessibilityValue(values.map { String(format: "%.0f%%", $0 * 100) }.joined(separator: ", "))
    }

    /// The centre line, and with a pitch destination a line at each octave the bars reach.
    private func grid(size: CGSize, semitone: Float?) -> some View {
        Path { p in
            let mid = size.height / 2
            p.move(to: CGPoint(x: Self.inset, y: mid))
            p.addLine(to: CGPoint(x: size.width - Self.inset, y: mid))
            if let semitone, semitone * 12 < 1 {
                var v = semitone * 12
                while v <= 1 {
                    for y in [mid - CGFloat(v) * half(size), mid + CGFloat(v) * half(size)] {
                        p.move(to: CGPoint(x: Self.inset, y: y))
                        p.addLine(to: CGPoint(x: size.width - Self.inset, y: y))
                    }
                    v += semitone * 12
                }
            }
        }
        .stroke(Theme.line, lineWidth: 1)
    }

    private func bar(_ k: Int, value: Float, size: CGSize, count: Int, fill: Color, lit: Bool) -> some View {
        let w = (size.width - 2 * Self.inset) / CGFloat(count)
        let h = max(2, CGFloat(abs(value)) * half(size))
        let mid = size.height / 2
        return ZStack(alignment: .topLeading) {
            if lit {
                // The step playing, or the one being edited: a block behind its whole column.
                RoundedRectangle(cornerRadius: Theme.Radius.tag)
                    .fill(Theme.panelHi)
                    .frame(width: w - Self.gap / 2, height: size.height - 2 * Self.inset)
                    .offset(x: Self.inset + CGFloat(k) * w + Self.gap / 4, y: Self.inset)
            }
            RoundedRectangle(cornerRadius: Theme.Radius.tag)
                .fill(fill)
                .frame(width: w - Self.gap, height: h)
                .offset(x: Self.inset + CGFloat(k) * w + Self.gap / 2, y: value >= 0 ? mid - h : mid)
        }
    }

    /// The value the slot sends out over a pass, through the bars' tops: each step ramps from where the last one left
    /// it over GLIDE (against how long a step lasts, `AppModel.seqStepSeconds`), so a long GLIDE draws slopes, and
    /// one longer than a step never reaches the bar. Each slide is drawn centred between the two bars (`centred`), half
    /// a GLIDE before it is heard: the line shows how smooth the steps are, the lit step when they play.
    private func glide(values: [Float], size: CGSize) -> some View {
        let glideSeconds = Double(model.value(sc_mod_param(Int32(slot), SC_MOD_GLIDE))) / 1000
        let g = glideSeconds / model.seqStepSeconds(slot: slot)
        let points = Self.centred(Self.glideLine(values, glide: g), by: min(g, 1) / 2, count: values.count)
        let w = (size.width - 2 * Self.inset) / CGFloat(values.count)
        let mid = size.height / 2
        return Path { p in
            for (i, pt) in points.enumerated() {
                let at = CGPoint(x: Self.inset + CGFloat(pt.x) * w, y: mid - CGFloat(pt.y) * half(size))
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
        }
        .stroke(Theme.playhead.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .allowsHitTesting(false)
    }

    /// The glided value over a pass of the steps, as a line: x in steps (0…count), y the value. `glide` is GLIDE over a
    /// step's length. It starts at the first step's value; each later step heads for its own at the rate that would get
    /// there in GLIDE from where it starts (`StepSeq` in the core).
    nonisolated static func glideLine(_ values: [Float], glide: Double) -> [(x: Double, y: Float)] {
        guard var at = values.first else { return [] }
        var line: [(x: Double, y: Float)] = []
        for (k, v) in values.enumerated() {
            let x = Double(k)
            line.append((x, at))
            if glide <= 0 {
                line.append((x, v))
                at = v
            } else if glide <= 1 {
                line.append((x + glide, v))
                at = v
            } else {
                at += (v - at) / Float(glide)
            }
        }
        line.append((Double(values.count), at))
        return line
    }

    /// A line (x 0…count) moved `shift` steps earlier, cut at 0 and held level to the end at `count`: it stops at the
    /// editor's edges rather than running round from the last step to the first.
    nonisolated static func centred(_ line: [(x: Double, y: Float)], by shift: Double, count: Int) -> [(x: Double, y: Float)] {
        guard shift > 0, let first = line.first, let last = line.last else { return line }
        let moved = line.map { (x: $0.x - shift, y: $0.y) }
        return [(0, first.y)] + moved.filter { $0.x > 0 } + [(Double(count), last.y)]
    }

    private func half(_ size: CGSize) -> CGFloat { size.height / 2 - Self.inset }

    private func index(at x: CGFloat, width: CGFloat, count: Int) -> Int {
        let w = (width - 2 * Self.inset) / CGFloat(count)
        return min(count - 1, max(0, Int(((x - Self.inset) / w).rounded(.down))))
    }

    /// Edits the bar under the drag's start, and only that one, to the finger's height.
    private func edit(size: CGSize, count: Int, semitone: Float?) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let k = editing ?? index(at: g.startLocation.x, width: size.width, count: count)
                editing = k
                let v = Self.snap(Float((size.height / 2 - g.location.y) / half(size)), semitone: semitone)
                let p = AppModel.seqStepParams(slot: slot)[k]
                if model.value(p) != v { model.set(p, v) }
            }
            .onEnded { _ in editing = nil }
    }

    /// An edited value, kept within -1…1 and, with a pitch destination, on a whole semitone.
    static func snap(_ v: Float, semitone: Float?) -> Float {
        let v = min(1, max(-1, v))
        guard let semitone, semitone < 1 else { return v }
        // The nearest whole semitone, or the one toward 0 where the nearest would be past the end.
        var n = (v / semitone).rounded()
        if abs(n * semitone) > 1 { n = (v / semitone).rounded(.towardZero) }
        return n * semitone
    }
}
