import SamplerCore
import SwiftUI

/// Loop overview for the selected track: peaks, loop window, tape head, chop slices and live
/// grains. Two draggable calipers set the loop window (`SC_P_START` / `SC_P_END`); dragging
/// inside the window moves both together. A tap (no drag) plays/pauses the track. With the SCRUB
/// button on, the calipers are locked and a finger on the waveform grabs the tape head anywhere in
/// the recording instead; a quick tap still plays/pauses there.
struct WaveformView: View {
    @Environment(AppModel.self) private var model
    @State private var drag: CaliperDrag?
    /// When the current touch began (for telling a quick tap from a scrub hold).
    @State private var touchStart: Date?

    /// What a drag gesture is moving, and the caliper values when it began.
    private struct CaliperDrag {
        enum Target { case start, end, window }
        let target: Target
        let start: Float
        let end: Float
    }

    /// Smallest window the calipers allow (fraction of the recording).
    private static let minGap: Float = 0.01
    /// How close (in points) a touch must be to grab a caliper.
    private static let grabRadius: CGFloat = 28
    /// Movement (in points) below which a touch counts as a tap rather than a caliper drag.
    private static let tapSlop: CGFloat = 6
    /// In scrub mode a touch also has to be shorter than this to count as a tap (a longer still
    /// touch is holding the tape).
    private static let scrubTapTime: TimeInterval = 0.25

    var body: some View {
        let st = model.selectedState
        let accent = Theme.tracks[model.selectedTrack]
        let peaks = model.waveform
        let grains = model.grains
        let calStart = model.value(SC_P_START)
        let calEnd = model.value(SC_P_END)
        let scrubMode = model.isScrubMode
        let scrubbing = model.scrubTrack == model.selectedTrack

        GeometryReader { geo in
            Canvas { ctx, size in
                let w = size.width, h = size.height
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(Theme.panel))

                guard !st.isEmpty else {
                    ctx.draw(Text("EMPTY · press REC").font(Theme.mono(11)).foregroundStyle(Theme.dim),
                             at: CGPoint(x: w / 2, y: h / 2))
                    return
                }

                let recording = st.status == SC_TRACK_RECORDING
                // Effective (post-modulation) window from the core.
                let windows: [ClosedRange<Float>] = recording ? []
                    : [st.loopStart...min(1, st.loopStart + st.loopLength)]
                for seg in windows {
                    let rect = CGRect(x: CGFloat(seg.lowerBound) * w, y: 0,
                                      width: CGFloat(seg.upperBound - seg.lowerBound) * w, height: h)
                    ctx.fill(Path(rect), with: .color(accent.opacity(0.12)))
                }

                // Peaks
                if !peaks.isEmpty {
                    let binW = w / CGFloat(peaks.count)
                    for (i, p) in peaks.enumerated() {
                        let x = CGFloat(i) * binW
                        let norm = (Float(i) + 0.5) / Float(peaks.count)
                        let inside = recording || windows.contains { $0.contains(norm) }
                        let ph = max(1, CGFloat(min(1, sqrt(p))) * (h * 0.42))
                        let rect = CGRect(x: x, y: h / 2 - ph, width: max(1, binW - 0.5), height: ph * 2)
                        ctx.fill(Path(rect), with: .color(recording ? Theme.record.opacity(0.8) : (inside ? accent : Theme.dim.opacity(0.4))))
                    }
                }

                // Chop slices
                if st.mode == SC_MODE_CHOP && !recording {
                    let n = max(1, Int(st.numSlices))
                    // Active slice: a faint fill, so the moving playhead is the only white line.
                    if st.chopPlayhead >= 0 {
                        let k = Int(st.currentSlice) % n
                        let x0 = CGFloat(st.loopStart + st.loopLength * Float(k) / Float(n)) * w
                        let sw = CGFloat(st.loopLength / Float(n)) * w
                        ctx.fill(Path(CGRect(x: x0, y: 0, width: sw, height: h)), with: .color(Theme.text.opacity(0.1)))
                    }
                    for k in 0..<n {
                        let x = fract(st.loopStart + st.loopLength * Float(k) / Float(n))
                        var p = Path()
                        p.move(to: CGPoint(x: CGFloat(x) * w, y: 0))
                        p.addLine(to: CGPoint(x: CGFloat(x) * w, y: h))
                        ctx.stroke(p, with: .color(Theme.line), lineWidth: 1)
                    }
                }

                // Grains
                for (i, g) in grains.enumerated() {
                    let y = h * (0.2 + 0.6 * CGFloat((i * 37) % 17) / 16)
                    let r: CGFloat = 3
                    ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(g) * w - r, y: y - r, width: 2 * r, height: 2 * r)),
                             with: .color(Theme.text.opacity(0.85)))
                }

                // The tape head runs in every mode and is the clock for chop slice triggers and synced
                // LFOs, but in Chop and Grain it isn't what you hear, so it stays hidden there unless
                // the finger is holding it in scrub mode. (Loop draws it as its position marker below.)
                if !recording && st.mode != SC_MODE_LOOP && scrubbing {
                    var p = Path()
                    let x = CGFloat(st.playhead) * w
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                    ctx.stroke(p, with: .color(Theme.playhead), lineWidth: 3)
                }

                // Loop with HEAD 2 on: the second read head, dashed white.
                if !recording && st.head2Playhead >= 0 {
                    var p = Path()
                    let x = CGFloat(st.head2Playhead) * w
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                    ctx.stroke(p, with: .color(Theme.playhead), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }

                // Position marker (not meaningful while recording). Loop: the head you hear.
                // Grain: where new grains spawn (POS + SCAN) with the spray range around it.
                // Chop: the read position of the sounding slice (hidden between gated slices).
                let headX: Float? = st.mode == SC_MODE_LOOP ? st.playhead
                    : st.mode == SC_MODE_CHOP && st.chopPlayhead >= 0 ? st.chopPlayhead : nil
                if !recording, let head = headX {
                    var p = Path()
                    let x = CGFloat(head) * w
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                    ctx.stroke(p, with: .color(Theme.playhead), lineWidth: scrubbing ? 3 : 1.5)
                } else if !recording && st.mode == SC_MODE_GRAIN {
                    let spray = min(1, max(0, model.effectiveValue(SC_P_GRAIN_SPRAY) ?? 0))
                    if spray > 0, st.loopLength > 0 {
                        // Band in window-relative space, split where it wraps around the window.
                        let rel = fract((st.grainCenter - st.loopStart) / st.loopLength)
                        let lo = rel - spray / 2, hi = rel + spray / 2
                        var segs: [(Float, Float)] = [(max(0, lo), min(1, hi))]
                        if lo < 0 { segs.append((1 + lo, 1)) }
                        if hi > 1 { segs.append((0, hi - 1)) }
                        for (a, b) in segs where b > a {
                            let x0 = CGFloat(st.loopStart + a * st.loopLength) * w
                            let x1 = CGFloat(st.loopStart + b * st.loopLength) * w
                            ctx.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: h)),
                                     with: .color(Theme.text.opacity(0.08)))
                        }
                    }
                    var p = Path()
                    let x = CGFloat(st.grainCenter) * w
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                    ctx.stroke(p, with: .color(Theme.playhead.opacity(0.9)),
                               style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }

                // Scrub grip on the tape head, shown only while the finger holds it.
                if !recording && scrubbing {
                    let x = CGFloat(st.playhead) * w
                    let r: CGFloat = 7
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: h / 2 - r, width: 2 * r, height: 2 * r)),
                             with: .color(Theme.playhead))
                }

                // Calipers sit at the effective (modulated) window.
                if !recording {
                    let effLo = st.loopStart, effHi = min(1, st.loopStart + st.loopLength)
                    for (eff, isStart) in [(effLo, true), (effHi, false)] {
                        let color = scrubMode ? Theme.dim.opacity(0.5) : isActive(isStart) ? Theme.text : accent
                        drawCaliper(ctx, x: CGFloat(eff) * w, h: h, isStart: isStart, color: color)
                    }
                    if drag != nil {
                        let secs = (calEnd - calStart) * st.lengthSeconds
                        ctx.draw(Text(String(format: "%.2fs", secs)).font(Theme.mono(10)).foregroundStyle(Theme.text),
                                 at: CGPoint(x: CGFloat(calStart + calEnd) / 2 * w, y: h - 10))
                    }
                }

                let label = recording ? String(format: "● REC %.1fs", st.lengthSeconds)
                                      : String(format: "%.2fs · %@", st.lengthSeconds, st.statusLabel)
                ctx.draw(Text(label).font(Theme.mono(10)).foregroundStyle(recording ? Theme.record : Theme.dim),
                         at: CGPoint(x: 10, y: 12), anchor: .leading)
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: geo.size.width, enabled: !st.isEmpty && st.status != SC_TRACK_RECORDING))
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                if !st.isEmpty && st.status != SC_TRACK_RECORDING {
                    Button { model.toggleScrubMode() } label: {
                        Label("SCRUB", systemImage: "hand.draw")
                            .font(Theme.mono(12, weight: .bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .foregroundStyle(scrubMode ? Theme.background : Theme.ui)
                            .background(RoundedRectangle(cornerRadius: 7).fill(scrubMode ? Theme.ui : Theme.panelHi))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .onDisappear { model.endScrub() }
    }

    private func fract(_ x: Float) -> Float { x - x.rounded(.down) }

    private func isActive(_ isStart: Bool) -> Bool {
        switch drag?.target {
        case .start: isStart
        case .end: !isStart
        case .window: true
        case nil: false
        }
    }

    /// A bracket: vertical line with short ticks pointing into the window at top and bottom.
    private func drawCaliper(_ ctx: GraphicsContext, x: CGFloat, h: CGFloat, isStart: Bool, color: Color) {
        let tick: CGFloat = isStart ? 7 : -7
        var p = Path()
        p.move(to: CGPoint(x: x + tick, y: 1))
        p.addLine(to: CGPoint(x: x, y: 1))
        p.addLine(to: CGPoint(x: x, y: h - 1))
        p.addLine(to: CGPoint(x: x + tick, y: h - 1))
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        // Grab tab at mid-height
        let tab = CGRect(x: isStart ? x : x - 6, y: h / 2 - 12, width: 6, height: 24)
        ctx.fill(Path(roundedRect: tab, cornerRadius: 2), with: .color(color))
    }

    /// Scrub mode: the finger holds the tape head. Otherwise it moves the calipers once the finger
    /// has moved past `tapSlop`; a touch that never does is a tap and toggles play/pause.
    private func dragGesture(width: CGFloat, enabled: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if touchStart == nil { touchStart = g.time }
                guard enabled, width > 0 else { return }
                if model.scrubTrack != nil || (drag == nil && model.isScrubMode) {
                    model.scrub(to: Float(min(max(0, g.location.x / width), 1)),
                                velocity: Float(g.velocity.width / width))
                    return
                }
                let s = model.value(SC_P_START), e = model.value(SC_P_END)
                if drag == nil {
                    guard hypot(g.translation.width, g.translation.height) >= Self.tapSlop else { return }
                    drag = CaliperDrag(target: pickTarget(at: g.startLocation.x, width: width, start: s, end: e),
                                       start: s, end: e)
                }
                guard let d = drag else { return }
                let x = Float(min(max(0, g.location.x / width), 1))
                let dx = Float(g.translation.width / width)
                switch d.target {
                case .start:
                    model.set(SC_P_START, min(x, e - Self.minGap))
                case .end:
                    model.set(SC_P_END, max(x, s + Self.minGap))
                case .window:
                    let len = d.end - d.start
                    let ns = min(max(0, d.start + dx), 1 - len)
                    model.set(SC_P_START, ns)
                    model.set(SC_P_END, ns + len)
                }
            }
            .onEnded { g in
                let still = hypot(g.translation.width, g.translation.height) < Self.tapSlop
                let quick = g.time.timeIntervalSince(touchStart ?? g.time) < Self.scrubTapTime
                let wasTap = enabled && drag == nil && still && (model.isScrubMode ? quick : model.scrubTrack == nil)
                drag = nil
                touchStart = nil
                model.endScrub()
                if wasTap { model.command(SC_CMD_PLAY) }
            }
    }

    /// Nearest caliper within reach; otherwise inside the window moves it, outside grabs the
    /// nearer caliper (so a drag starting outside the window snaps that edge to the touch).
    private func pickTarget(at px: CGFloat, width: CGFloat, start: Float, end: Float) -> CaliperDrag.Target {
        let x = Float(px / width)
        let ds = abs(CGFloat(x - start)) * width
        let de = abs(CGFloat(x - end)) * width
        if min(ds, de) <= Self.grabRadius {
            if ds == de { return x < start ? .start : .end } // stacked calipers: pick by side
            return ds < de ? .start : .end
        }
        if x > start && x < end { return .window }
        return x <= start ? .start : .end
    }
}
