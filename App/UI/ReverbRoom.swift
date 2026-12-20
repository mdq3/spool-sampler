import PlatformUI
import SamplerCore
import SwiftUI

/// The REVERB tab's room: the shared reverb as an isometric wireframe box, with a live spectrogram of its return inside.
/// - Its length is DECAY.
/// - Its cross-section is SIZE: the box gets wider and taller together.
/// - Its far roof drops with DAMP: the room closes down towards the end of the tail, where the highs have gone.
/// The box stays centred and grows or shrinks about its centre; the three are set with knobs under it. SHIMMER shows
/// as its edges wobbling (`drawShimmer`).
/// Each track is a pin on the floor in its lane; push it back into the room for more send (shown at the top left while
/// dragged, over the room), double tap it for the default.
/// The spectrogram's ridges are the return's spectrum, lows on the left: a new one starts at the front opening and
/// travels back to reach the end wall 3 s later, whatever the DECAY (`ReverbSpectrogram`).
struct ReverbRoom: View {
    @Environment(AppModel.self) private var model

    /// The box's dimensions over each param's range (at its knob position), in room units.
    static let lengthRange: ClosedRange<CGFloat> = 84 ... 176
    static let widthRange: ClosedRange<CGFloat> = 68 ... 124
    static let heightRange: ClosedRange<CGFloat> = 42 ... 84
    /// How far the far roof drops at DAMP 100%, as a fraction of the height.
    static let taper: CGFloat = 0.7
    /// The spectrogram's range, floor to roof.
    static let spectrumRange: ClosedRange<Float> = -84 ... -12

    private static let c30: CGFloat = 0.866
    /// The screen direction along the room (+l), per unit.
    private static let alongDir = CGVector(dx: c30, dy: -0.5)
    /// How close a touch must start to a pin to take it.
    private static let reach: CGFloat = 28

    /// A pin being dragged: its track, the room and its send when it began (`origin`: where, so a cancelled drag isn't
    /// mistaken for the next one).
    private struct Grab {
        let origin: CGPoint
        let track: Int
        let room: Room
        let send: Float
    }

    @State private var grab: Grab?
    /// The last tap on a pin (a touch that didn't move it): its track and when, so a second one soon after on the same
    /// pin puts its send back to its default.
    @State private var lastTap: (track: Int, time: Date)?

    var body: some View {
        GeometryReader { geo in
            let room = Room(model: model, size: geo.size)
            Canvas { ctx, _ in draw(&ctx, room) }
                .contentShape(Rectangle())
                // A hand where a drag would catch a pin.
                .pointerCursor { grab != nil ? .grabbing : pin(at: $0, room) != nil ? .grab : nil }
                // High priority: a drag in the room moves a handle rather than the tray or its scroll view.
                .highPriorityGesture(drag(room))
        }
        .overlay(alignment: .topLeading) { pinReadout.allowsHitTesting(false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reverb sends")
        .accessibilityValue((0..<CoreEngine.trackCount).map {
            "T\($0 + 1) \(model.display(SC_P_SEND_REVERB, model.value(SC_P_SEND_REVERB, track: $0)))"
        }.joined(separator: ", "))
    }

    /// The send of the pin being dragged, at the top left.
    @ViewBuilder private var pinReadout: some View {
        if let t = grab?.track {
            let v = model.value(SC_P_SEND_REVERB, track: t)
            (Text("T\(t + 1) SEND ").font(Self.readoutLabel) + Text(model.display(SC_P_SEND_REVERB, v)).font(Self.readoutValue))
                .foregroundStyle(Theme.tracks[t])
        }
    }

    private static let readoutLabel = Theme.mono(12, weight: .semibold)
    private static let readoutValue = Theme.mono(13)

    // MARK: - Geometry

    /// The box as the params set it, centred in the view and fitted so the largest box fits.
    struct Room {
        let center: CGPoint
        let unit: CGFloat
        let length, width, height, farHeight: CGFloat
        let sends: [Float]

        @MainActor init(model: AppModel, size: CGSize) {
            func norm(_ p: SCParamID) -> CGFloat { CGFloat(model.spec(p).toNorm(model.value(p))) }
            func lerp(_ r: ClosedRange<CGFloat>, _ t: CGFloat) -> CGFloat { r.lowerBound + (r.upperBound - r.lowerBound) * t }
            length = lerp(ReverbRoom.lengthRange, norm(SC_G_REVERB_DECAY))
            let s = norm(SC_G_REVERB_SIZE)
            width = lerp(ReverbRoom.widthRange, s)
            height = lerp(ReverbRoom.heightRange, s)
            farHeight = height * (1 - ReverbRoom.taper * CGFloat(model.value(SC_G_REVERB_DAMP)))
            sends = (0..<CoreEngine.trackCount).map { model.value(SC_P_SEND_REVERB, track: $0) }
            let lMax = ReverbRoom.lengthRange.upperBound, wMax = ReverbRoom.widthRange.upperBound
            let hMax = ReverbRoom.heightRange.upperBound
            let margin: CGFloat = 6, below: CGFloat = 0
            let spanX = size.width - 2 * margin
            let spanY = size.height - 2 * margin - below
            unit = max(0.2, min(spanX / ((lMax + wMax) * ReverbRoom.c30), spanY / ((lMax + wMax) * 0.5 + hMax)))
            center = CGPoint(x: size.width / 2, y: margin + spanY / 2)
        }

        /// A point in the room (l along it from the front, w across it from the near side, h up) on screen.
        func p(_ l: CGFloat, _ w: CGFloat, _ h: CGFloat = 0) -> CGPoint {
            let dl = l - length / 2, dw = w - width / 2, dh = h - height / 2
            return CGPoint(x: center.x + (dl - dw) * ReverbRoom.c30 * unit, y: center.y - ((dl + dw) * 0.5 + dh) * unit)
        }

        /// The roof's height at a point along the room (it tapers from the front to the end wall).
        func roof(at l: CGFloat) -> CGFloat { height + (farHeight - height) * l / max(1, length) }

        /// Track 1's lane is the far one (on the left on screen), the last track's the near one.
        func lane(_ track: Int) -> CGFloat {
            width * (CGFloat(sends.count - track) - 0.5) / CGFloat(max(1, sends.count))
        }
        func pinBase(_ track: Int) -> CGPoint { p(CGFloat(sends[track]) * length, lane(track)) }
        func pinHead(_ track: Int) -> CGPoint { let b = pinBase(track); return CGPoint(x: b.x, y: b.y - 28) }
    }

    // MARK: - Drawing

    private func draw(_ ctx: inout GraphicsContext, _ r: Room) {
        let wire = Theme.wire.opacity(0.85), hidden = Theme.wireHidden
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: CGFloat = 1.2, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
        }
        let L = r.length, W = r.width, H = r.height, He = r.farHeight

        // The floor's lanes, then the spectrogram, then the whole wireframe over it: the far edges, the near ones
        // and the end wall.
        for t in 0..<CoreEngine.trackCount {
            line(r.p(0, r.lane(t)), r.p(L, r.lane(t)), hidden, 1, dash: [2, 4])
        }

        drawSpectrogram(&ctx, r)

        let behind = [(r.p(L, W), r.p(0, W)), (r.p(L, 0), r.p(L, W)), (r.p(L, W), r.p(L, W, He))]
        let near = [(r.p(0, W, H), r.p(L, W, He)), (r.p(0, W), r.p(0, W, H)), (r.p(0, 0, H), r.p(0, W, H)),
                    (r.p(0, 0), r.p(L, 0)), (r.p(0, 0), r.p(0, W)), (r.p(0, 0), r.p(0, 0, H)),
                    (r.p(0, 0, H), r.p(L, 0, He)), (r.p(L, 0), r.p(L, 0, He)), (r.p(L, 0, He), r.p(L, W, He))]
        let edges = behind.map { ($0.0, $0.1, hidden, CGFloat(1)) } + near.map { ($0.0, $0.1, wire, CGFloat(1.2)) }
        drawShimmer(&ctx, edges: edges)

        // Pins, back to front, each with its track's number in its head.
        let order = (0..<CoreEngine.trackCount).sorted {
            Float(r.lane($0)) + r.sends[$0] * Float(r.length) > Float(r.lane($1)) + r.sends[$1] * Float(r.length)
        }
        for t in order {
            let color = Theme.tracks[t], base = r.pinBase(t), head = r.pinHead(t)
            ctx.stroke(Path(ellipseIn: CGRect(x: base.x - 8, y: base.y - 4, width: 16, height: 8)), with: .color(color),
                       lineWidth: 1.5)
            line(base, head, color, 2)
            let radius: CGFloat = grab?.track == t ? 11 : 9
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - radius, y: head.y - radius, width: 2 * radius, height: 2 * radius)),
                     with: .color(color))
            ctx.draw(Text("\(t + 1)").font(Theme.Fonts.strong).foregroundStyle(Theme.onAccent), at: head)
        }
    }

    /// The room's edges, wobbling with SHIMMER: each is drawn as a tight sine wave across its line that travels along
    /// it, deeper the higher SHIMMER is (straight at 0). The wave fades out towards each end so the corners stay joined,
    /// and moves with the spectrogram's clock (only while the tab is shown).
    private func drawShimmer(_ ctx: inout GraphicsContext, edges: [(CGPoint, CGPoint, Color, CGFloat)]) {
        let depth = 5 * CGFloat(model.value(SC_G_SHIMMER)) // points either side of the line
        let wavelength: CGFloat = 9, speed: CGFloat = 24 // points, points a second
        let phase = CGFloat(model.reverbSpectrogram.now.truncatingRemainder(dividingBy: 1000)) * speed
        for (a, b, color, width) in edges {
            var path = Path()
            path.move(to: a)
            let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
            if depth > 0.05, length > 1 {
                let nx = -dy / length, ny = dx / length // across the line
                let steps = max(2, Int(length / 1.5))
                for i in 1...steps {
                    let t = CGFloat(i) / CGFloat(steps), along = t * length
                    let off = depth * sin(.pi * t) * sin(2 * .pi * (along - phase) / wavelength)
                    path.addLine(to: CGPoint(x: a.x + dx * t + nx * off, y: a.y + dy * t + ny * off))
                }
            } else {
                path.addLine(to: b)
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }

    /// The ridges as unfilled outlines, oldest (furthest back) first, each at the level it was taken (its line dims with
    /// age).
    private func drawSpectrogram(_ ctx: inout GraphicsContext, _ r: Room) {
        let spectrogram = model.reverbSpectrogram
        let range = Self.spectrumRange
        let bands = ReverbSpectrogram.bandCount
        for ridge in spectrogram.ridges.reversed() {
            let depth = spectrogram.depth(ridge)
            guard depth < 1, ridge.levels.count == bands else { continue }
            let l = 3 + (r.length - 6) * CGFloat(depth)
            let top = r.roof(at: l) - 2
            var heights: [CGFloat] = []
            for db in ridge.levels {
                let n = (db - range.lowerBound) / (range.upperBound - range.lowerBound)
                heights.append(min(top, max(0, CGFloat(n)) * top))
            }
            guard (heights.max() ?? 0) > 0.5 else { continue }
            var path = Path()
            path.move(to: r.p(l, r.width - 2))
            for (b, h) in heights.enumerated() {
                path.addLine(to: r.p(l, r.width - 2 - (r.width - 4) * CGFloat(b) / CGFloat(bands - 1), h))
            }
            path.addLine(to: r.p(l, 2)) // open along the floor, unfilled: a wireframe, so the lanes show through
            // Coloured across the frequencies (lows warm, highs cool), dimming with age.
            let opacity = 0.2 + 0.75 * Double(1 - depth)
            let gradient = Gradient(colors: Theme.spectrum.map { $0.opacity(opacity) })
            ctx.stroke(path, with: .linearGradient(gradient, startPoint: r.p(l, r.width - 2), endPoint: r.p(l, 2)),
                       style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }

    }

    // MARK: - Gestures

    /// The pin nearest a touch starting at `pt`, if it's close enough (its head or its base).
    private func pin(at pt: CGPoint, _ r: Room) -> Int? {
        func dist(_ a: CGPoint) -> CGFloat { hypot(a.x - pt.x, a.y - pt.y) }
        let near = (0..<CoreEngine.trackCount).map { ($0, min(dist(r.pinHead($0)), dist(r.pinBase($0)))) }
            .filter { $0.1 <= Self.reach }
        return near.min { $0.1 < $1.1 }?.0
    }

    /// Drags a pin along its lane, relative to where it was (no jump to the finger); a double tap on it resets its send.
    private func drag(_ room: Room) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if grab?.origin != g.startLocation {
                    grab = nil
                    guard let t = pin(at: g.startLocation, room) else { return }
                    grab = Grab(origin: g.startLocation, track: t, room: room,
                                send: model.value(SC_P_SEND_REVERB, track: t))
                }
                guard let grab else { return }
                let along = g.translation.width * Self.alongDir.dx + g.translation.height * Self.alongDir.dy
                let send = grab.send + Float(along / grab.room.unit / max(1, grab.room.length))
                model.set(SC_P_SEND_REVERB, min(1, max(0, send)), track: grab.track)
            }
            .onEnded { g in
                defer { grab = nil }
                guard let t = grab?.track, hypot(g.translation.width, g.translation.height) < 6 else {
                    lastTap = nil
                    return
                }
                let now = Date()
                if let last = lastTap, last.track == t, now.timeIntervalSince(last.time) < 0.35 {
                    model.set(SC_P_SEND_REVERB, model.spec(SC_P_SEND_REVERB).defaultValue, track: t)
                    lastTap = nil
                } else {
                    lastTap = (t, now)
                }
            }
    }
}
