import CoreGraphics
import Foundation
import SamplerCore

/// What the waveform shows over the peaks for a track, worked out from its state. Positions are
/// fractions of the recording. `WaveformView` only draws this, so the rules live here, testable.
struct WaveformOverlay: Equatable {
    /// The effective (modulated) loop window: shaded, its peaks drawn in the track colour, and
    /// framed by the calipers. Nil while recording.
    var window: ClosedRange<Float>?
    /// Chop: slice boundaries, and the sounding slice (a faint fill).
    var sliceLines: [Float] = []
    var activeSlice: ClosedRange<Float>?
    /// The tape head in Chop/Grain, drawn only while a finger holds it in scrub mode (thick).
    var tapeHead: Float?
    /// Loop with HEAD 2 on: the second read head (dashed).
    var head2: Float?
    /// Position marker: Loop's tape head, or Chop's sounding read position (hidden between gated
    /// slices). Thick while scrubbing.
    var marker: Float?
    var markerThick = false
    /// Grain: where new grains spawn (dashed), with the spray band around it, split where it
    /// wraps around the loop window.
    var grainCenter: Float?
    var sprayBands: [ClosedRange<Float>] = []
    /// Grip on the tape head while a finger holds it.
    var scrubGrip: Float?
    /// SCRUB mode locks the calipers: they are drawn dimmed.
    var calipersLocked = false

    init(state st: SCTrackState, scrubMode: Bool, scrubbing: Bool, spray: Float) {
        guard st.status != SC_TRACK_EMPTY, st.status != SC_TRACK_RECORDING else { return }
        let window = st.loopStart...min(1, st.loopStart + st.loopLength)
        self.window = window
        calipersLocked = scrubMode

        if st.mode == SC_MODE_CHOP {
            let n = max(1, Int(st.numSlices))
            let sliceLen = st.loopLength / Float(n)
            sliceLines = (0..<n).map { fract(st.loopStart + sliceLen * Float($0)) }
            if st.chopPlayhead >= 0 {
                let a = st.loopStart + sliceLen * Float(Int(st.currentSlice) % n)
                activeSlice = a...(a + sliceLen)
            }
        }

        // The tape head runs in every mode and is the clock for chop slice triggers and synced
        // LFOs, but in Chop and Grain it isn't what you hear, so it stays hidden there unless the
        // finger is holding it in scrub mode. (Loop draws it as its position marker.)
        if st.mode != SC_MODE_LOOP && scrubbing { tapeHead = st.playhead }
        if st.head2Playhead >= 0 { head2 = st.head2Playhead }

        if st.mode == SC_MODE_LOOP {
            marker = st.playhead
        } else if st.mode == SC_MODE_CHOP {
            marker = st.chopPlayhead >= 0 ? st.chopPlayhead : nil
        } else if st.mode == SC_MODE_GRAIN {
            grainCenter = st.grainCenter
            sprayBands = Self.sprayBands(center: st.grainCenter, spray: spray,
                                         loopStart: st.loopStart, loopLength: st.loopLength)
        }
        markerThick = scrubbing
        if scrubbing { scrubGrip = st.playhead }
    }

    /// The spray band around `center`, `spray` wide in loop-window terms, wrapped inside the window.
    static func sprayBands(center: Float, spray: Float, loopStart: Float, loopLength: Float) -> [ClosedRange<Float>] {
        let spray = min(1, max(0, spray))
        guard spray > 0, loopLength > 0 else { return [] }
        let rel = fract((center - loopStart) / loopLength)
        let lo = rel - spray / 2, hi = rel + spray / 2
        var segs: [(Float, Float)] = [(max(0, lo), min(1, hi))]
        if lo < 0 { segs.append((1 + lo, 1)) }
        if hi > 1 { segs.append((0, hi - 1)) }
        return segs.filter { $0.1 > $0.0 }.map { (loopStart + $0.0 * loopLength)...(loopStart + $0.1 * loopLength) }
    }
}

private func fract(_ x: Float) -> Float { x - x.rounded(.down) }

/// The waveform's touch rules: what a touch grabs, how a caliper drag moves the window, and when
/// a touch was a tap (play/pause) rather than a drag or a scrub hold.
enum CaliperGesture {
    enum Target: Equatable { case start, end, window }

    /// Smallest window the calipers allow (fraction of the recording).
    static let minGap: Float = 0.01
    /// How close (in points) a touch must be to grab a caliper.
    static let grabRadius: CGFloat = 28
    /// Movement (in points) below which a touch counts as a tap rather than a caliper drag.
    static let tapSlop: CGFloat = 6
    /// In scrub mode a touch also has to be shorter than this to count as a tap (a longer still
    /// touch is holding the tape).
    static let scrubTapTime: TimeInterval = 0.25

    /// Nearest caliper within reach; otherwise inside the window moves it, outside grabs the
    /// nearer caliper (so a drag starting outside the window snaps that edge to the touch).
    static func pickTarget(at px: CGFloat, width: CGFloat, start: Float, end: Float) -> Target {
        let x = Float(px / width)
        let ds = abs(CGFloat(x - start)) * width
        let de = abs(CGFloat(x - end)) * width
        if min(ds, de) <= grabRadius {
            if ds == de { return x < start ? .start : .end } // stacked calipers: pick by side
            return ds < de ? .start : .end
        }
        if x > start && x < end { return .window }
        return x <= start ? .start : .end
    }

    /// New calipers for a drag. `began` is the calipers when the drag started, `current` now;
    /// `x` is the finger (0...1 of the width) and `dx` its travel since the drag began. With a `snap`
    /// step (SNAP CALIPER on, `snapStep`) an edge lands on the nearest beat line (or the recording's end),
    /// and a moved window keeps its length with its start on one.
    static func drag(_ target: Target, began: (start: Float, end: Float), current: (start: Float, end: Float),
                     x: Float, dx: Float, snap: Float? = nil) -> (start: Float, end: Float) {
        let x = min(max(0, x), 1)
        switch target {
        case .start:
            var s = snapped(x, step: snap)
            if let step = snap, s > current.end - minGap {
                s = ((current.end - minGap) / step).rounded(.down) * step // the last line that leaves room
            }
            return (max(0, min(s, current.end - minGap)), current.end)
        case .end:
            var e = snapped(x, step: snap)
            if let step = snap, e < current.start + minGap {
                e = min(1, ((current.start + minGap) / step).rounded(.up) * step) // the first line that leaves room
            }
            return (current.start, min(1, max(e, current.start + minGap)))
        case .window:
            let len = began.end - began.start
            let s = min(max(0, snapped(began.start + dx, step: snap)), 1 - len)
            return (s, s + len)
        }
    }

    /// The grid a drag snaps to, as a fraction of the recording: a beat at the clock's tempo, the beat lines
    /// `BeatGrid` draws (bar lines fall on beats too). Nil when SNAP CALIPER is off or there is no recording.
    static func snapStep(on: Bool, lengthSeconds: Float, beatSeconds: Double) -> Float? {
        guard on, lengthSeconds > 0, beatSeconds > 0 else { return nil }
        return Float(beatSeconds / Double(lengthSeconds))
    }

    /// `x` moved to the nearest grid line, or to the recording's end (1) if that is nearer.
    static func snapped(_ x: Float, step: Float?) -> Float {
        guard let step, step > 0 else { return x }
        let line = (x / step).rounded() * step
        return line <= 1 && abs(line - x) < abs(1 - x) ? line : 1
    }

    /// Whether a touch goes to the tape head: one already holding it carries on, and in scrub
    /// mode a new touch grabs it (unless a caliper drag is under way).
    static func scrubs(holdingTape: Bool, dragging: Bool, scrubMode: Bool) -> Bool {
        holdingTape || (!dragging && scrubMode)
    }

    /// A touch that ended without moving the calipers is a tap. In scrub mode it also has to be
    /// quick (a longer still touch was holding the tape); otherwise it must not have held the tape.
    static func isTap(enabled: Bool, dragged: Bool, moved: CGFloat, duration: TimeInterval,
                      scrubMode: Bool, heldTape: Bool) -> Bool {
        guard enabled, !dragged, moved < tapSlop else { return false }
        return scrubMode ? duration < scrubTapTime : !heldTape
    }
}

/// Bar and beat lines behind the peaks, at the clock's tempo and meter, counted from the start of the
/// recording (whole-bar takes start on a downbeat). Positions are fractions of the recording. Beats
/// closer together than `minSpacing` points are left out; bars too, keeping every 2nd, 4th… bar.
struct BeatGrid: Equatable {
    var bars: [Float] = []
    var beats: [Float] = []

    init(lengthSeconds: Float, beatSeconds: Double, beatsPerBar: Int, width: CGFloat, minSpacing: CGFloat = 6) {
        guard lengthSeconds > 0, beatSeconds > 0, beatsPerBar > 0, width > 0 else { return }
        let length = Double(lengthSeconds)
        let beatPoints = CGFloat(beatSeconds / length) * width
        let barPoints = beatPoints * CGFloat(beatsPerBar)
        var barStep = 1
        while barPoints * CGFloat(barStep) < minSpacing { barStep *= 2 }
        let showBeats = beatPoints >= minSpacing
        let total = Int((length / beatSeconds).rounded(.up))
        for i in 1..<max(1, total) {
            let f = Float(Double(i) * beatSeconds / length)
            guard f < 0.999 else { break }
            if i % beatsPerBar == 0 {
                if (i / beatsPerBar) % barStep == 0 { bars.append(f) }
            } else if showBeats {
                beats.append(f)
            }
        }
    }
}

/// A grain drawn on the waveform: a line where it started reading, bright when it spawns and fading out over the
/// time it sounds (at least `minTicks`, so short grains still show). Ages a step per `AppModel.tick()`.
struct GrainLine: Equatable {
    static let ticksPerSecond: Float = 30
    static let minTicks = 8
    /// Lines kept at once (the newest): DENSITY times SIZE beyond this is a wash anyway.
    static let maxShown = 96

    let position: Float
    let life: Int
    private(set) var age = 0

    init(position: Float, seconds: Float) {
        self.position = position
        life = max(Self.minTicks, Int((seconds * Self.ticksPerSecond).rounded(.up)))
    }

    /// 1 when it spawns, falling to 0 as its life runs out.
    var fade: Float { 1 - Float(age) / Float(life) }

    /// A tick older, or nil once its life is over.
    func aged() -> GrainLine? {
        var g = self
        g.age += 1
        return g.age < life ? g : nil
    }
}

/// A Level-triggered envelope's THRESH (`AppModel.envThresholds`), drawn on the waveform as a line above the centre
/// where the peaks reach it, labelled ENV (ENV n when several are on).
struct EnvThreshold: Equatable {
    let slot: Int
    /// THRESH as a linear gain (peak amplitude).
    let gain: Float
    /// The envelope's value now (0…1): the line brightens as it fires.
    let value: Float

    /// Distance from the centre, as a fraction of the height, on the waveform's peak scale (√amplitude x 0.42).
    var offset: CGFloat { CGFloat(min(1, gain.squareRoot())) * 0.42 }

    static func label(slot: Int, among count: Int) -> String { count > 1 ? "ENV \(slot + 1)" : "ENV" }

    /// The waveform's status text ("7.31s · PLAY") takes its top `statusBand` points; the label sits above its line
    /// unless that would run into it (THRESH near the top), then below.
    static let statusBand: CGFloat = 22
    static let labelHeight: CGFloat = 12
    static func labelBelow(lineY: CGFloat) -> Bool { lineY - 3 - labelHeight < statusBand }
}

/// What VoiceOver reads and does on the waveform: the take, its loop window and head, spoken; and a caliper moved a
/// step at a time (the drag's counterpart).
enum WaveformAccessibility {
    /// A free (unsnapped) VoiceOver step of a caliper, as a fraction of the recording.
    static let freeStep: Float = 0.02

    /// The waveform's spoken value: what the track holds and what it is doing. `bars` is the bar count while it
    /// records in whole bars (`AppModel.recordingBars`).
    static func summary(_ st: TrackStatus, lengthSeconds: Float, start: Float, end: Float, playhead: Float,
                        bars: String?) -> String {
        if st.isCountingIn { return "Counting in, \(st.countIn)" }
        if st.isEmpty { return "Empty" }
        if st.status == SC_TRACK_RECORDING {
            return "Recording, " + (bars.map { $0.lowercased() } ?? seconds(lengthSeconds))
        }
        let state = switch st.status {
        case SC_TRACK_PLAYING: "Playing"
        case SC_TRACK_OVERDUBBING: "Overdubbing"
        default: st.isPaused ? "Paused" : "Stopped"
        }
        let (a, b) = (min(start, end), max(start, end))
        var parts = [state, seconds(lengthSeconds)]
        if a > 0.0005 || b < 0.9995 { parts.append("loop \(seconds(a * lengthSeconds, unit: false)) to \(seconds(b * lengthSeconds))") }
        parts.append("head at \(seconds(playhead * lengthSeconds))")
        return parts.joined(separator: ", ")
    }

    /// "2.5 seconds" (or just "2.5").
    static func seconds(_ s: Float, unit: Bool = true) -> String {
        let n = String(format: "%.1f", s)
        return unit ? "\(n) second\(n == "1.0" ? "" : "s")" : n
    }

    /// The calipers after one VoiceOver swipe on an edge: to the next beat line that way with a `snap` step
    /// (`CaliperGesture.snapStep`), else `freeStep`; never closer to the other edge than `CaliperGesture.minGap`, nor
    /// past either end of the recording.
    static func nudge(_ target: CaliperGesture.Target, up: Bool, start: Float, end: Float,
                      snap: Float?) -> (start: Float, end: Float) {
        let gap = CaliperGesture.minGap
        func moved(_ x: Float) -> Float {
            guard let step = snap, step > 0 else { return x + (up ? freeStep : -freeStep) }
            let k = x / step
            // The next line strictly beyond x (x on a line moves a whole step).
            let line = up ? ((k + 1e-4).rounded(.down) + 1) * step : ((k - 1e-4).rounded(.up) - 1) * step
            return up && line > 1 ? 1 : line // the recording's end counts as a line
        }
        switch target {
        case .start: return (min(max(0, moved(start)), end - gap), end)
        case .end: return (start, max(min(1, moved(end)), start + gap))
        case .window: return (start, end)
        }
    }
}
