import Observation
import SamplerCore

/// One observable value. A view that reads `value` redraws only when this one changes, not when a neighbour in the
/// same array does; `update` assigns only on a change (an assignment of an equal value would still redraw).
@Observable @MainActor
final class Cell<Value: Equatable> {
    private(set) var value: Value

    init(_ value: Value) { self.value = value }

    func update(_ v: Value) {
        if v != value { value = v }
    }
}

/// What a track is doing, without what moves while it plays (head, levels, LFOs): it changes on a press, a cue, a
/// count-in beat or a finished take, so the transport and pads redraw only then.
struct TrackStatus: Equatable {
    var status: SCTrackStatus
    var mode: SCPlayMode
    var countIn: Int32
    var finishing: Bool
    var cued: Bool
    var paused: Bool
    var takeBpm: Float
    var takeMeter: Int32
    var takeBeats: Int32

    init(_ s: SCTrackState) {
        status = s.status
        mode = s.mode
        countIn = s.countIn
        finishing = s.finishing != 0
        cued = s.cued != 0
        paused = s.paused != 0
        takeBpm = s.take.bpm
        takeMeter = s.take.meter
        takeBeats = s.take.beats
    }

    /// The tape's grid (bpm 0: none).
    var take: SCTake { SCTake(bpm: takeBpm, meter: takeMeter, beats: takeBeats) }

    var statusLabel: String {
        if countIn > 0 { return "COUNT-IN \(countIn)" }
        return switch status {
        case SC_TRACK_RECORDING: "REC"
        case SC_TRACK_PLAYING: "PLAY"
        case SC_TRACK_OVERDUBBING: "DUB"
        case SC_TRACK_STOPPED: paused ? "PAUSE" : "STOP"
        default: "EMPTY"
        }
    }

    var isWriting: Bool { status == SC_TRACK_RECORDING || status == SC_TRACK_OVERDUBBING }
    /// Armed: waiting out the count-in before it records.
    var isCountingIn: Bool { countIn > 0 }
    /// Told to stop, recording on to its bar line: the transport has taken the press.
    var isFinishing: Bool { finishing }
    /// PLAY or retrigger waiting for its beat or bar (launch quantize).
    var isCued: Bool { cued }
    var isEmpty: Bool { status == SC_TRACK_EMPTY }
    /// Stopped by PLAY where its head was (STOP sends it back to the loop start instead).
    var isPaused: Bool { status == SC_TRACK_STOPPED && paused }
    var isRunning: Bool { status == SC_TRACK_PLAYING || status == SC_TRACK_OVERDUBBING }
}

/// One track's telemetry, split by how often each part changes so a view redraws only for what it shows: `status`
/// on a press, `peak` / `scope` / `modValues` / `compReduction` while it sounds, `state` (everything, the head
/// included) on every tick while it plays: only the waveform, which draws the head, reads that. Each param's
/// post-modulation value is its own `Cell`, so a knob redraws when an LFO moves its own param only.
@Observable @MainActor
final class TrackTelemetry {
    /// The whole state as of the last tick: changes every tick while the track plays (the head moves).
    private(set) var state: SCTrackState
    private(set) var status: TrackStatus
    /// Output peak, decaying.
    private(set) var peak: Float
    /// Each mod slot's value now: -1…1 for an LFO or a sequence, 0…1 for an envelope.
    private(set) var modValues: [Float]
    /// Each sequence slot's step now (-1 for the other slots).
    private(set) var modSteps: [Int]
    /// The compressor's gain reduction now, dB ≥ 0.
    private(set) var compReduction: Float
    /// The pad's oscilloscope trace.
    private(set) var scope: [Float] = []
    /// Post-modulation track params, one cell each.
    @ObservationIgnored let effective: [Cell<Float>]

    init(state: SCTrackState, effective: [Float]) {
        self.state = state
        status = TrackStatus(state)
        peak = state.peak
        modValues = Self.modValues(state)
        modSteps = Self.modSteps(state)
        compReduction = state.compReduction
        self.effective = effective.map { Cell($0) }
    }

    /// Takes the latest state from the core, assigning only what changed.
    func update(state s: SCTrackState, effective e: [Float], scope sc: [Float]) {
        if !Self.sameBytes(s, state) { state = s }
        let st = TrackStatus(s)
        if st != status { status = st }
        if s.peak != peak { peak = s.peak }
        let m = Self.modValues(s)
        if m != modValues { modValues = m }
        let st2 = Self.modSteps(s)
        if st2 != modSteps { modSteps = st2 }
        if s.compReduction != compReduction { compReduction = s.compReduction }
        if sc != scope { scope = sc }
        for (cell, v) in zip(effective, e) { cell.update(v) }
    }

    private static func modValues(_ s: SCTrackState) -> [Float] {
        withUnsafeBytes(of: s.modValues) { Array($0.bindMemory(to: Float.self)) }
    }

    private static func modSteps(_ s: SCTrackState) -> [Int] {
        withUnsafeBytes(of: s.modSteps) { $0.bindMemory(to: Int32.self).map(Int.init) }
    }

    /// Whether two plain C structs hold the same bytes (C structs aren't Equatable in Swift).
    private static func sameBytes<T>(_ a: T, _ b: T) -> Bool {
        withUnsafeBytes(of: a) { x in withUnsafeBytes(of: b) { y in x.elementsEqual(y) } }
    }
}

/// The same questions of the whole state (the waveform and tests have it), answered by `TrackStatus`.
extension SCTrackState {
    var statusLabel: String { TrackStatus(self).statusLabel }
    var isWriting: Bool { TrackStatus(self).isWriting }
    var isCountingIn: Bool { TrackStatus(self).isCountingIn }
    var isFinishing: Bool { TrackStatus(self).isFinishing }
    var isCued: Bool { TrackStatus(self).isCued }
    var isEmpty: Bool { TrackStatus(self).isEmpty }
    var isPaused: Bool { TrackStatus(self).isPaused }
    var isRunning: Bool { TrackStatus(self).isRunning }
}
