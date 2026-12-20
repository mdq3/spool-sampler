import PlatformUI
import SamplerCore
import SwiftUI

/// Loop overview for the selected track: peaks, loop window, tape head, chop slices and grains
/// (a line where each started, fading out). Two draggable calipers set the loop window (`SC_P_START` / `SC_P_END`); dragging
/// inside the window moves both together. With SNAP CALIPER on (TAPE page) they land on the beat lines drawn behind
/// the peaks. A tap (no drag) plays/pauses the track. With the SCRUB button on, the calipers are locked and a finger on
/// the waveform grabs the tape head anywhere in the recording instead; a quick tap still plays/pauses there.
struct WaveformView: View {
    @Environment(AppModel.self) private var model
    @State private var drag: CaliperDrag?
    /// When the current touch began (for telling a quick tap from a scrub hold).
    @State private var touchStart: Date?

    /// What a drag gesture is moving, and the caliper values when it began.
    private struct CaliperDrag {
        let target: CaliperGesture.Target
        let start: Float
        let end: Float
    }

    var body: some View {
        let st = model.selected.state
        let accent = Theme.tracks[model.selectedTrack]
        let peaks = model.waveform
        let grainLines = model.grainLines
        let calStart = model.value(SC_P_START)
        let calEnd = model.value(SC_P_END)
        let scrubMode = model.isScrubMode
        let scrubbing = model.scrubTrack == model.selectedTrack
        let beatSeconds = model.beatSeconds
        let beatsPerBar = model.beatsPerBar
        let thresholds = model.envThresholds

        GeometryReader { geo in
            Canvas { ctx, size in
                let w = size.width, h = size.height
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Theme.Radius.panel), with: .color(Theme.panel))

                guard !st.isEmpty else {
                    if st.isCountingIn {
                        ctx.draw(Text("COUNT-IN · \(st.countIn)").font(Theme.Fonts.title)
                                    .foregroundStyle(Theme.record),
                                 at: CGPoint(x: w / 2, y: h / 2))
                    } else {
                        ctx.draw(Text("EMPTY · press REC").font(Theme.mono(11)).foregroundStyle(Theme.dim),
                                 at: CGPoint(x: w / 2, y: h / 2))
                    }
                    return
                }

                let recording = st.status == SC_TRACK_RECORDING
                let o = WaveformOverlay(state: st, scrubMode: scrubMode, scrubbing: scrubbing,
                                        spray: model.effectiveValue(SC_P_GRAIN_SPRAY) ?? 0)
                func x(_ f: Float) -> CGFloat { CGFloat(f) * w }
                func band(_ r: ClosedRange<Float>) -> Path {
                    Path(CGRect(x: x(r.lowerBound), y: 0, width: x(r.upperBound) - x(r.lowerBound), height: h))
                }
                func line(at f: Float) -> Path {
                    var p = Path()
                    p.move(to: CGPoint(x: x(f), y: 0))
                    p.addLine(to: CGPoint(x: x(f), y: h))
                    return p
                }
                let dashed = StrokeStyle(lineWidth: 1.5, dash: [4, 3])

                if let win = o.window { ctx.fill(band(win), with: .color(accent.opacity(0.12))) }

                // Bar and beat lines behind the peaks.
                let grid = BeatGrid(lengthSeconds: st.lengthSeconds, beatSeconds: beatSeconds,
                                    beatsPerBar: beatsPerBar, width: w)
                for f in grid.beats { ctx.stroke(line(at: f), with: .color(Theme.dim.opacity(0.22)), lineWidth: 1) }
                for f in grid.bars { ctx.stroke(line(at: f), with: .color(Theme.dim.opacity(0.55)), lineWidth: 1.5) }

                // Peaks
                if !peaks.isEmpty {
                    let binW = w / CGFloat(peaks.count)
                    for (i, p) in peaks.enumerated() {
                        let norm = (Float(i) + 0.5) / Float(peaks.count)
                        let inside = recording || o.window?.contains(norm) == true
                        let ph = max(1, CGFloat(min(1, sqrt(p))) * (h * 0.42))
                        let rect = CGRect(x: CGFloat(i) * binW, y: h / 2 - ph, width: max(1, binW - 0.5), height: ph * 2)
                        ctx.fill(Path(rect), with: .color(recording ? Theme.record.opacity(0.8) : (inside ? accent : Theme.dim.opacity(0.4))))
                    }
                }

                // Chop slices. Active slice: a faint fill, so the moving playhead is the only white line.
                if let a = o.activeSlice { ctx.fill(band(a), with: .color(Theme.text.opacity(0.1))) }
                for f in o.sliceLines { ctx.stroke(line(at: f), with: .color(accent.opacity(0.7)), lineWidth: 0.75) }

                // Grains: a line where each started, fading out over its life.
                for g in grainLines {
                    let fade = Double(g.fade)
                    ctx.stroke(line(at: g.position), with: .color(Theme.text.opacity(0.7 * fade * fade)), lineWidth: 1.5)
                }

                // Level-triggered envelopes: THRESH where the peaks reach it, brightening as the envelope fires.
                for t in thresholds {
                    // Above the centre only: the peaks are mirrored, so the top half says it all.
                    let y = h / 2 - t.offset * h
                    let color = Theme.text.opacity(0.5 + 0.5 * Double(t.value))
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: w, y: y))
                    ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    let below = EnvThreshold.labelBelow(lineY: y)
                    ctx.draw(Text(EnvThreshold.label(slot: t.slot, among: thresholds.count))
                                .font(Theme.Fonts.strong).foregroundStyle(color),
                             at: CGPoint(x: 10, y: below ? y + 3 : y - 3), anchor: below ? .topLeading : .bottomLeading)
                }

                if let f = o.tapeHead { ctx.stroke(line(at: f), with: .color(Theme.playhead), lineWidth: 3) }
                if let f = o.head2 { ctx.stroke(line(at: f), with: .color(Theme.playhead), style: dashed) }
                if let f = o.marker {
                    ctx.stroke(line(at: f), with: .color(Theme.playhead), lineWidth: o.markerThick ? 3 : 1.5)
                }
                for b in o.sprayBands { ctx.fill(band(b), with: .color(Theme.text.opacity(0.08))) }
                if let f = o.grainCenter { ctx.stroke(line(at: f), with: .color(Theme.playhead.opacity(0.9)), style: dashed) }
                if let f = o.scrubGrip {
                    let r: CGFloat = 7
                    ctx.fill(Path(ellipseIn: CGRect(x: x(f) - r, y: h / 2 - r, width: 2 * r, height: 2 * r)),
                             with: .color(Theme.playhead))
                }

                // Calipers sit at the effective (modulated) window.
                if let win = o.window {
                    for (eff, isStart) in [(win.lowerBound, true), (win.upperBound, false)] {
                        let color = o.calipersLocked ? Theme.dim.opacity(0.5) : isActive(isStart) ? Theme.text : accent
                        drawCaliper(ctx, x: x(eff), h: h, isStart: isStart, color: color)
                    }
                    if drag != nil {
                        let secs = (calEnd - calStart) * st.lengthSeconds
                        ctx.draw(Text(String(format: "%.2fs", secs)).font(Theme.Fonts.value).foregroundStyle(Theme.text),
                                 at: CGPoint(x: CGFloat(calStart + calEnd) / 2 * w, y: h - 10))
                    }
                }

                let label = recording ? model.recordingBars(st).map { "● REC \($0)" } ?? String(format: "● REC %.1fs", st.lengthSeconds)
                                      : String(format: "%.2fs · %@", st.lengthSeconds, st.statusLabel)
                ctx.draw(Text(label).font(Theme.Fonts.value).foregroundStyle(recording ? Theme.record : Theme.dim),
                         at: CGPoint(x: 10, y: 12), anchor: .leading)
            }
            .contentShape(Rectangle())
            .pointerCursor { p in
                caliperCursor(at: p.x, width: geo.size.width, enabled: !st.isEmpty && st.status != SC_TRACK_RECORDING)
            }
            .gesture(dragGesture(width: geo.size.width, enabled: !st.isEmpty && st.status != SC_TRACK_RECORDING))
            .accessibilityElement()
            .accessibilityLabel("Track \(model.selectedTrack + 1) waveform")
            .accessibilityValue(WaveformAccessibility.summary(
                TrackStatus(st), lengthSeconds: st.lengthSeconds, start: calStart, end: calEnd, playhead: st.playhead,
                bars: model.recordingBars(st)))
            .accessibilityHint(st.isEmpty || st.status == SC_TRACK_RECORDING ? "" : "Double-tap to play or pause")
            .accessibilityAction {
                guard !st.isEmpty, st.status != SC_TRACK_RECORDING else { return }
                model.transport(SC_CMD_PLAY)
            }
            // Only a button while a tap plays or pauses it.
            .accessibilityRemoveTraits(st.isEmpty || st.status == SC_TRACK_RECORDING ? .isButton : [])
            .accessibilitySortPriority(3)
            .overlay {
                // VoiceOver's calipers: one adjustable element on each (drawn by the canvas; touches go to it).
                if !st.isEmpty && st.status != SC_TRACK_RECORDING && !scrubMode {
                    caliperElement(isStart: true, at: calStart, lengthSeconds: st.lengthSeconds, size: geo.size)
                    caliperElement(isStart: false, at: calEnd, lengthSeconds: st.lengthSeconds, size: geo.size)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                if !st.isEmpty && st.status != SC_TRACK_RECORDING {
                    Button { model.toggleScrubMode() } label: {
                        Label("SCRUB", systemImage: "hand.draw")
                            .font(Theme.mono(14, weight: .bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .foregroundStyle(scrubMode ? Theme.background : Theme.ui)
                            .background(RoundedRectangle(cornerRadius: 7).fill(scrubMode ? accent : Theme.panelHi))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        // Its own group for VoiceOver, read in this order: the waveform, its calipers, then SCRUB.
        .accessibilityElement(children: .contain)
        .onDisappear { model.endScrub() }
    }

    /// An invisible element over a caliper, for VoiceOver: its position spoken in seconds, swiped up or down a step
    /// (to the next beat line with SNAP CALIPER on).
    private func caliperElement(isStart: Bool, at f: Float, lengthSeconds: Float, size: CGSize) -> some View {
        Color.clear
            .frame(width: CaliperGesture.grabRadius, height: size.height)
            .position(x: CGFloat(f) * size.width, y: size.height / 2)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(isStart ? "Loop start" : "Loop end")
            .accessibilityAdjustableAction { direction in
                let snap = CaliperGesture.snapStep(on: model.value(SC_P_SNAP_CALIPER) > 0.5, lengthSeconds: lengthSeconds,
                                                   beatSeconds: model.beatSeconds)
                let s = model.value(SC_P_START), e = model.value(SC_P_END)
                let next = WaveformAccessibility.nudge(isStart ? .start : .end, up: direction == .increment,
                                                       start: s, end: e, snap: snap)
                if next.start != s { model.set(SC_P_START, next.start) }
                if next.end != e { model.set(SC_P_END, next.end) }
            }
            .accessibilityValue(WaveformAccessibility.seconds(f * lengthSeconds))
            .accessibilitySortPriority(isStart ? 2 : 1)
    }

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

    /// What a drag from here would do (Mac): hold the tape in scrub mode, move the window from inside it, else move the
    /// caliper it would pick (`CaliperGesture.pickTarget`).
    private func caliperCursor(at x: CGFloat, width: CGFloat, enabled: Bool) -> PointerCursor? {
        guard enabled, width > 0 else { return nil }
        if model.isScrubMode || model.scrubTrack != nil { return model.scrubTrack != nil ? .grabbing : .grab }
        let target = drag?.target ?? CaliperGesture.pickTarget(at: x, width: width, start: model.value(SC_P_START),
                                                                end: model.value(SC_P_END))
        if target == .window { return drag == nil ? .grab : .grabbing }
        return .leftRight
    }

    /// Scrub mode: the finger holds the tape head. Otherwise it moves the calipers once the finger
    /// has moved past `tapSlop`; a touch that never does is a tap and toggles play/pause.
    private func dragGesture(width: CGFloat, enabled: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                if touchStart == nil { touchStart = g.time }
                guard enabled, width > 0 else { return }
                if CaliperGesture.scrubs(holdingTape: model.scrubTrack != nil, dragging: drag != nil,
                                         scrubMode: model.isScrubMode) {
                    model.scrub(to: Float(min(max(0, g.location.x / width), 1)),
                                velocity: Float(g.velocity.width / width))
                    return
                }
                let s = model.value(SC_P_START), e = model.value(SC_P_END)
                if drag == nil {
                    guard hypot(g.translation.width, g.translation.height) >= CaliperGesture.tapSlop else { return }
                    drag = CaliperDrag(target: CaliperGesture.pickTarget(at: g.startLocation.x, width: width, start: s, end: e),
                                       start: s, end: e)
                }
                guard let d = drag else { return }
                let snap = CaliperGesture.snapStep(on: model.value(SC_P_SNAP_CALIPER) > 0.5,
                                                   lengthSeconds: model.selected.state.lengthSeconds,
                                                   beatSeconds: model.beatSeconds)
                let next = CaliperGesture.drag(d.target, began: (d.start, d.end), current: (s, e),
                                               x: Float(g.location.x / width), dx: Float(g.translation.width / width),
                                               snap: snap)
                if next.start != s { model.set(SC_P_START, next.start) }
                if next.end != e { model.set(SC_P_END, next.end) }
            }
            .onEnded { g in
                let wasTap = CaliperGesture.isTap(enabled: enabled, dragged: drag != nil,
                                                  moved: hypot(g.translation.width, g.translation.height),
                                                  duration: g.time.timeIntervalSince(touchStart ?? g.time),
                                                  scrubMode: model.isScrubMode, heldTape: model.scrubTrack != nil)
                drag = nil
                touchStart = nil
                model.endScrub()
                if wasTap { model.transport(SC_CMD_PLAY) }
            }
    }
}
