import Foundation
import SamplerCore
import Testing

/// Drives the engine offline: alternately pushes input and renders, like the real audio graph.
final class Harness {
    let engine: OpaquePointer
    private(set) var sampleRate: Double
    private(set) var frame = 0

    init(maxSeconds: Double = 10, sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        engine = sc_create(sampleRate, maxSeconds)!
        allSwitchesOn()
        // The click defaults to Rec (a count-in bar before each take) and Loop Bars to Auto (takes in whole bars), and
        // Sync to Bar (PLAY waits for the downbeat); tests record and play at once, unless they set these.
        set(SC_G_CLICK, SC_CLICK_OFF)
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) {
            set(SC_P_REC_BARS, 0, track: t)
            set(SC_P_LAUNCH, SC_LAUNCH_OFF, track: t)
        }
    }

    /// Turns every insert's and LFO's ON switch on with MIX / DEPTH (and an envelope's DEPTH) at 0 (and BITS at 16), so a test sets
    /// only the amount it wants to hear. `OnSwitchTests` covers the switches themselves.
    func allSwitchesOn() {
        let inserts: [(SCParamID, SCParamID)] = [(SC_P_CRUSH_ON, SC_P_CRUSH_MIX), (SC_P_RING_ON, SC_P_RING_MIX),
                                                 (SC_P_PITCH_ON, SC_P_PITCH_MIX), (SC_P_PHASER_ON, SC_P_PHASER_MIX),
                                                 (SC_P_CHORUS_ON, SC_P_CHORUS_MIX), (SC_P_FILTER_ON, SC_P_FILTER_MIX),
                                                 (SC_P_COMP_ON, SC_P_COMP_MIX), (SC_P_DIST_ON, SC_P_DIST_MIX)]
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) {
            for (on, mix) in inserts {
                set(on, 1, track: t)
                set(mix, 0, track: t)
            }
            set(SC_P_CRUSH_BITS, 16, track: t)
            for slot: Int32 in 0..<Int32(SC_NUM_MODS) {
                set(sc_mod_param(slot, SC_MOD_ON), 1, track: t)
                set(sc_mod_param(slot, SC_MOD_DEPTH), 0, track: t)
                set(sc_mod_param(slot, SC_MOD_ENV_DEPTH), 0, track: t)
            }
        }
    }

    /// Changes the engine's rate (resampling the loops), as the app does while audio is stopped.
    func setSampleRate(_ sr: Double) {
        sc_set_sample_rate(engine, sr)
        sampleRate = sr
    }

    deinit { sc_destroy(engine) }

    @discardableResult
    func run(seconds: Double, chunk: Int = 256, input: (Int) -> Float = { _ in 0 },
             inputR: ((Int) -> Float)? = nil) -> (l: [Float], r: [Float]) {
        let total = Int(seconds * sampleRate)
        var outL = [Float](), outR = [Float]()
        outL.reserveCapacity(total)
        outR.reserveCapacity(total)
        var inBuf = [Float](repeating: 0, count: chunk)
        var inBufR = [Float](repeating: 0, count: chunk)
        var l = [Float](repeating: 0, count: chunk)
        var r = [Float](repeating: 0, count: chunk)
        var done = 0
        while done < total {
            let n = min(chunk, total - done)
            for i in 0..<n { inBuf[i] = input(frame + i) }
            if let inputR {
                for i in 0..<n { inBufR[i] = inputR(frame + i) }
                sc_process_input(engine, inBuf, inBufR, Int32(n))
            } else {
                sc_process_input(engine, inBuf, nil, Int32(n)) // mono: the core copies it to both sides
            }
            sc_render(engine, &l, &r, Int32(n))
            outL.append(contentsOf: l[0..<n])
            outR.append(contentsOf: r[0..<n])
            done += n
            frame += n
        }
        return (outL, outR)
    }

    func command(_ c: SCCommand, track: Int32 = 0) { sc_send_command(engine, track, c) }

    @discardableResult
    func set(_ p: SCParamID, _ v: Float, track: Int32 = 0) -> Float { sc_set_param(engine, track, p, v) }

    /// Sets a choice param to one of its named values (`SC_CLICK_ON`, `SC_FILTER_COMB`…).
    @discardableResult
    func set<V: RawRepresentable>(_ p: SCParamID, _ v: V, track: Int32 = 0) -> Float where V.RawValue == UInt32 {
        set(p, Float(v.rawValue), track: track)
    }

    func setMode(_ m: SCPlayMode, track: Int32 = 0) { set(SC_P_MODE, Float(m.rawValue), track: track) }

    func state(_ track: Int32 = 0) -> SCTrackState { sc_track_state(engine, track) }

    /// Dry sound only, so tails don't blur measurements.
    func dryOnly(track: Int32 = 0) {
        set(SC_P_SEND_REVERB, 0, track: track)
        set(SC_P_SEND_DELAY, 0, track: track)
    }

    func sine(_ freq: Double, _ amp: Float) -> (Int) -> Float {
        { [sampleRate] i in amp * Float(sin(2 * .pi * freq * Double(i) / sampleRate)) }
    }

    /// Records `seconds` of a sine into the track and closes the loop.
    func recordSine(seconds: Double, track: Int32 = 0, amp: Float = 0.5, chunk: Int = 256) {
        command(SC_CMD_RECORD, track: track)
        run(seconds: seconds, chunk: chunk, input: sine(440, amp))
        command(SC_CMD_RECORD, track: track)
    }
}

/// Strongest power within `width` Hz of `freq` (for slightly detuned tones).
func bandPower(_ x: [Float], _ freq: Double, _ sr: Double, width: Double = 4) -> Double {
    stride(from: freq - width, through: freq + width, by: 0.25).map { power(x, $0, sr) }.max()!
}

/// Power of `x` at `freq` (single-bin DFT).
func power(_ x: [Float], _ freq: Double, _ sr: Double) -> Double {
    var re = 0.0, im = 0.0
    for (i, v) in x.enumerated() {
        let w = 2 * Double.pi * freq * Double(i) / sr
        re += Double(v) * cos(w)
        im += Double(v) * sin(w)
    }
    return re * re + im * im
}

func rms<C: Collection>(_ x: C) -> Float where C.Element == Float {
    guard !x.isEmpty else { return 0 }
    return sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(x.count))
}

func param(_ i: Int) -> SCParamID { SCParamID(rawValue: UInt32(i)) }

/// A seeded generator (SplitMix64), so a test that draws random values fails the same way every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func destIndex(of p: SCParamID) -> Float {
    for i in 1...sc_mod_dest_count() where sc_mod_dest_param(i) == p { return Float(i) }
    return 0
}

/// Amplitude of the `freq` component of `x` (a single-bin DFT). `hann`: windowed, so tones further than a few bins
/// away leak in less.
func toneAmplitude(_ x: ArraySlice<Float>, freq: Double, sampleRate: Double = 48_000, hann: Bool = false) -> Float {
    var re = 0.0, im = 0.0
    let n = Double(x.count)
    for (i, v) in x.enumerated() {
        let w = hann ? 0.5 - 0.5 * cos(2 * .pi * Double(i) / n) : 1
        let a = 2 * .pi * freq * Double(i) / sampleRate
        re += w * Double(v) * cos(a)
        im -= w * Double(v) * sin(a)
    }
    return Float((hann ? 4 : 2) * sqrt(re * re + im * im) / n)
}

func db(_ ratio: Float) -> Float { 20 * log10(max(ratio, 1e-9)) }

/// Deterministic white noise in -amp...amp.
func noise(_ amp: Float) -> (Int) -> Float {
    { i in
        var x = UInt32(truncatingIfNeeded: i &* 747_796_405 &+ 2_891_336_453)
        x = ((x >> ((x >> 28) &+ 4)) ^ x) &* 277_803_737
        x = (x >> 22) ^ x
        return amp * (Float(x) / Float(UInt32.max) * 2 - 1)
    }
}

/// A choice param's label for value `v`.
func choiceLabel(_ p: SCParamID, _ v: Int) -> String { String(cString: sc_param_choice_label(p, Int32(v))) }

/// How bright a signal is: the level of its first difference over its own (rises with the share of high frequencies;
/// 0 for DC, about 2 at Nyquist).
func brightness<C: Collection>(_ x: C) -> Float where C.Element == Float, C.Index == Int {
    guard x.count > 1 else { return 0 }
    let d = zip(x.dropFirst(), x).map { $0 - $1 }
    return rms(d) / max(rms(x), 1e-12)
}
