import PlatformUI
import SamplerCore
import SwiftUI

/// The DELAY tab's pad: one puck sets TIME across and FEEDBACK up (labelled up the left side). On Tempo the pad is a
/// column per note value (the puck snaps to them, the straight ones labelled along the bottom); on Free, TIME runs along
/// its knob's curve.
/// Ripples show the echoes as they sound: as each repeat of a hit going into the delay (`DelayEchoes`) comes back, one
/// delay time after the last, a ripple spreads out from the puck and fades. How far it reaches is how far that repeat
/// has fallen from the first (the feedback: at 100% every one reaches as far as the first, lower each falls short of
/// the one before); how bright, how loud it is. A first repeat reaches across the whole pad, so a puck in a corner
/// still shows them. Nothing going in, no ripples.
/// - L/R SPREAD starts them alternately left and right of the puck (ping-pong);
/// - a darker TONE thickens and dims the later ones;
/// - with REVERSE each closes in on the puck instead, arriving as the repeat does, as the reversed repeats swell.
/// With Reduce Motion each shows at its full reach and fades, without moving.
struct EchoPad: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The pad's margins: the puck stays whole at the edges; the feedback axis has the left strip, the note labels
    /// the bottom one.
    nonisolated private static let inset: CGFloat = 16
    nonisolated private static let axisStrip: CGFloat = 34
    nonisolated private static let labelStrip: CGFloat = 18
    /// How far left or right of the puck a ripple starts at full L/R SPREAD (alternating, the first repeat left).
    private static let spreadOffset: CGFloat = 28

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let pad = Pad(size: geo.size)
            // Redrawn every frame only while a ring may be lit.
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.1 : nil, paused: model.delayEchoes.hits.isEmpty)) { timeline in
                Canvas { ctx, _ in
                    draw(&ctx, pad, now: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
            .contentShape(Rectangle())
            .pointerCursor(.crosshair) // a click puts the puck there
            // High priority: a drag on the pad moves the puck rather than the tray or its scroll view.
            .highPriorityGesture(drag(pad))
        }
        .clipped() // straight on the page's background: the ripples stop at the graph's edges
        .overlay(alignment: .topLeading) {
            readout.padding(.leading, Self.axisStrip).padding(.top, 2).allowsHitTesting(false) // over the plot's left edge
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Delay time and feedback")
        .accessibilityValue("\(timeText), feedback \(model.display(SC_G_DELAY_FEEDBACK, model.value(SC_G_DELAY_FEEDBACK)))")
    }

    // MARK: - Values

    private var synced: Bool { model.value(SC_G_DELAY_SYNC) > 0.5 }
    private var noteIndex: Int { Int(model.value(SC_G_DELAY_NOTE).rounded()) }

    private var timeText: String {
        let ms = model.display(SC_G_DELAY_TIME, Float(model.delaySeconds * 1000))
        return synced ? "\(model.display(SC_G_DELAY_NOTE, Float(noteIndex))) · \(ms)" : ms
    }

    /// TIME and FEEDBACK, at the top left.
    private var readout: some View {
        HStack(spacing: 12) {
            (Text("TIME ").font(Self.readoutLabel) + Text(timeText).font(Self.readoutValue))
            (Text("FEEDBACK ").font(Self.readoutLabel)
                + Text(model.display(SC_G_DELAY_FEEDBACK, model.value(SC_G_DELAY_FEEDBACK))).font(Self.readoutValue))
        }
        .foregroundStyle(dragging ? Theme.global : Theme.dim)
    }

    private static let readoutLabel = Theme.mono(10, weight: .semibold)
    private static let readoutValue = Theme.mono(11, weight: .bold)

    // MARK: - Geometry

    /// The area the puck moves in.
    struct Pad {
        let area: CGRect
        let size: CGSize

        init(size: CGSize) {
            self.size = size
            let top = EchoPad.inset + 14 // under the readout
            area = CGRect(x: EchoPad.axisStrip, y: top, width: max(1, size.width - EchoPad.axisStrip - EchoPad.inset),
                          height: max(1, size.height - top - EchoPad.labelStrip - 4))
        }

        /// The x of a note value's column (its centre).
        func column(_ i: Int) -> CGFloat {
            area.minX + (CGFloat(i) + 0.5) * area.width / CGFloat(SC_NOTE_COUNT)
        }
        func x(norm: CGFloat) -> CGFloat { area.minX + norm * area.width }
        func y(feedback: CGFloat) -> CGFloat { area.maxY - feedback * area.height }
    }

    /// Where the puck is: across by TIME (its note's column, or its knob position), up by FEEDBACK.
    private func puck(_ pad: Pad) -> CGPoint {
        let x = synced ? pad.column(noteIndex) : pad.x(norm: CGFloat(model.spec(SC_G_DELAY_TIME).toNorm(model.value(SC_G_DELAY_TIME))))
        let fb = model.spec(SC_G_DELAY_FEEDBACK).toNorm(model.value(SC_G_DELAY_FEEDBACK))
        return CGPoint(x: x, y: pad.y(feedback: CGFloat(fb)))
    }

    // MARK: - Drawing

    private func draw(_ ctx: inout GraphicsContext, _ pad: Pad, now: TimeInterval) {
        drawGrid(&ctx, pad)
        let p = puck(pad)
        drawRings(&ctx, pad, puck: p, now: now)
        let r: CGFloat = dragging ? 13 : 11
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(Theme.global))
        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(Theme.onAccent))
    }

    /// The time grid (a column per note value on Tempo, the straight ones solid and labelled, the dotted and triplet
    /// ones dashed; the time's ticks on Free) and the feedback axis up the left: its name, and 0, 50 and 100% with a
    /// rule across at each. Drawn straight on the page's background, so the grid is in `Theme.line` and the axes (the
    /// left edge and 0%) in `Theme.dim`.
    private func drawGrid(_ ctx: inout GraphicsContext, _ pad: Pad) {
        let area = pad.area
        let labelY = area.maxY + Self.labelStrip / 2 + 1 // just under the axis
        func rule(_ a: CGPoint, _ b: CGPoint, _ color: Color = Theme.line, dashed: Bool = false) {
            var line = Path()
            line.move(to: a)
            line.addLine(to: b)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dashed ? [2, 4] : []))
        }

        if synced {
            for i in 0..<Int(SC_NOTE_COUNT) {
                let x = pad.column(i)
                let label = model.display(SC_G_DELAY_NOTE, Float(i))
                let straight = !(label.hasSuffix("D") || label.hasSuffix("T"))
                rule(CGPoint(x: x, y: area.minY), CGPoint(x: x, y: area.maxY), dashed: !straight)
                guard i == noteIndex || straight else { continue }
                ctx.draw(Text(label).font(i == noteIndex ? Theme.Fonts.tag : Theme.Fonts.axis)
                            .foregroundStyle(i == noteIndex ? Theme.global : Theme.dim),
                         at: CGPoint(x: x, y: labelY))
            }
        } else {
            let spec = model.spec(SC_G_DELAY_TIME)
            for ms: Float in [10, 100, 250, 500, 1000, 2000] {
                let x = pad.x(norm: CGFloat(spec.toNorm(ms)))
                rule(CGPoint(x: x, y: area.minY), CGPoint(x: x, y: area.maxY))
                ctx.draw(Text(model.display(SC_G_DELAY_TIME, ms)).font(Theme.Fonts.axis).foregroundStyle(Theme.dim),
                         at: CGPoint(x: x, y: labelY))
            }
        }

        let fbSpec = model.spec(SC_G_DELAY_FEEDBACK)
        for n: CGFloat in [0, 0.5, 1] {
            let y = pad.y(feedback: n)
            rule(CGPoint(x: area.minX, y: y), CGPoint(x: area.maxX, y: y), n == 0 ? Theme.dim : Theme.line)
            ctx.draw(Text(model.display(SC_G_DELAY_FEEDBACK, fbSpec.fromNorm(Float(n)))).font(Theme.Fonts.axis)
                        .foregroundStyle(Theme.dim),
                     at: CGPoint(x: area.minX - 4, y: y), anchor: .trailing)
        }
        rule(CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.minX, y: area.maxY), Theme.dim) // the feedback axis
        // The axis's name, reading up the left edge, centred on the feedback range.
        var name = ctx
        name.translateBy(x: 9, y: area.midY)
        name.rotate(by: .degrees(-90))
        name.draw(Text("FEEDBACK").font(Theme.Fonts.axis).tracking(1.5).foregroundStyle(Theme.dim), at: .zero)
    }

    /// A ripple for each repeat out now: from the puck out to its reach (a share of the pad by how loud it is), fading as
    /// it goes; with REVERSE, from its reach in to the puck, brightening.
    private func drawRings(_ ctx: inout GraphicsContext, _ pad: Pad, puck p: CGPoint, now: TimeInterval) {
        let seconds = model.delaySeconds
        let fb = model.value(SC_G_DELAY_FEEDBACK), tone = model.value(SC_G_DELAY_TONE)
        let spread = CGFloat(model.value(SC_G_DELAY_WIDTH)), reverse = model.value(SC_G_DELAY_REVERSE) > 0.5
        let rings = DelayEchoes.rings(model.delayEchoes.hits, now: now, seconds: seconds, feedback: fb, reverse: reverse)
        guard !rings.isEmpty else { return }
        let life = DelayEchoes.ripple
        // A hit's first repeat reaches across the pad (from a corner too); each after it falls short by the feedback, the
        // quietest a quarter of that.
        let reach = 0.85 * max(pad.area.width, pad.area.height)
        for ring in rings {
            let k = Float(ring.repeatIndex)
            let side: CGFloat = ring.repeatIndex % 2 == 1 ? -1 : 1 // the first repeat on the left
            // 0 as it leaves the puck, 1 at its reach (the other way round with REVERSE).
            let t = CGFloat(min(1, max(0, reverse ? 1 + ring.age / life : ring.age / life)))
            let travelled = reduceMotion ? 1 : (reverse ? 1 - t : 1 - (1 - t) * (1 - t)) // eased out
            let fade = reverse ? t : 1 - t
            let center = CGPoint(x: p.x + side * spread * Self.spreadOffset, y: p.y)
            let radius = 14 + (reach * CGFloat(0.25 + 0.75 * ring.reach) - 14) * travelled
            // Always a sharp line: a darker TONE shows as each repeat dimmer than the last, never a wider, softer one.
            let width: CGFloat = 1.5
            let bright = CGFloat(0.5 + 0.5 * pow(tone, k))
            let opacity = min(1, CGFloat(0.45 + 0.55 * ring.strength) * bright * fade)
            let color = side < 0 ? Theme.global : Theme.text
            ctx.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                       with: .color(color.opacity(opacity)), lineWidth: width)
        }
    }

    // MARK: - Gestures

    /// Puts the puck under the finger: TIME from across (snapped to a note value on Tempo), FEEDBACK from up.
    private func drag(_ pad: Pad) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                dragging = true
                let area = pad.area
                let nx = Float(min(1, max(0, (g.location.x - area.minX) / area.width)))
                let ny = Float(min(1, max(0, (area.maxY - g.location.y) / area.height)))
                if synced {
                    let i = min(Int(SC_NOTE_COUNT) - 1, Int(nx * Float(SC_NOTE_COUNT)))
                    if i != noteIndex { model.set(SC_G_DELAY_NOTE, Float(i)) }
                } else {
                    model.set(SC_G_DELAY_TIME, model.spec(SC_G_DELAY_TIME).fromNorm(nx))
                }
                model.set(SC_G_DELAY_FEEDBACK, model.spec(SC_G_DELAY_FEEDBACK).fromNorm(ny))
            }
            .onEnded { _ in dragging = false }
    }
}
