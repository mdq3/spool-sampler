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
        // The click defaults to Rec (a count-in bar before each take) and Loop Bars to Auto (takes in whole bars); tests
        // record at once, as long as they like, unless they set these.
        set(SC_G_CLICK, 0)
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) { set(SC_P_REC_BARS, 0, track: t) }
    }

    /// Turns every insert's and LFO's ON switch on with MIX / DEPTH (and an envelope's DEPTH) at 0 (and BITS at 16), so a test sets
    /// only the amount it wants to hear. `OnSwitchTests` covers the switches themselves.
    func allSwitchesOn() {
        let inserts: [(SCParamID, SCParamID)] = [(SC_P_CRUSH_ON, SC_P_CRUSH_MIX), (SC_P_RING_ON, SC_P_RING_MIX),
                                                 (SC_P_PITCH_ON, SC_P_PITCH_MIX), (SC_P_PHASER_ON, SC_P_PHASER_MIX),
                                                 (SC_P_CHORUS_ON, SC_P_CHORUS_MIX), (SC_P_FILTER_ON, SC_P_FILTER_MIX),
                                                 (SC_P_COMP_ON, SC_P_COMP_MIX)]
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
    func run(seconds: Double, chunk: Int = 256, input: (Int) -> Float = { _ in 0 }) -> (l: [Float], r: [Float]) {
        let total = Int(seconds * sampleRate)
        var outL = [Float](), outR = [Float]()
        outL.reserveCapacity(total)
        outR.reserveCapacity(total)
        var inBuf = [Float](repeating: 0, count: chunk)
        var l = [Float](repeating: 0, count: chunk)
        var r = [Float](repeating: 0, count: chunk)
        var done = 0
        while done < total {
            let n = min(chunk, total - done)
            for i in 0..<n { inBuf[i] = input(frame + i) }
            sc_process_input(engine, inBuf, nil, Int32(n))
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

@Suite struct ParamTableTests {
    @Test func everyParamIsWellFormed() {
        for i in 0..<Int(SC_PARAM_COUNT.rawValue) {
            let info = sc_param_info(param(i))
            #expect(info.name != nil, "param \(i) has no name")
            #expect(info.minValue < info.maxValue, "param \(i) range")
            #expect(info.defaultValue >= info.minValue && info.defaultValue <= info.maxValue, "param \(i) default")
            #expect((info.isGlobal != 0) == (i >= Int(SC_TRACK_PARAM_COUNT.rawValue)))
            let n = sc_param_to_norm(param(i), info.defaultValue)
            let back = sc_norm_to_param(param(i), n)
            #expect(abs(back - info.defaultValue) < 1e-3 * (info.maxValue - info.minValue) + 1e-5, "param \(i) round trip")
        }
    }

    @Test func modDestinationsAreModulatable() {
        let count = sc_mod_dest_count()
        #expect(count > 10)
        for i in 1...count {
            #expect(sc_param_info(sc_mod_dest_param(i)).isModulatable != 0)
        }
        #expect(sc_param_info(sc_mod_param(0, SC_MOD_DEST)).maxValue == Float(count))
        // No "none": every LFO aims somewhere, the first destination by default (its ON switch turns it off).
        let dest = sc_param_info(sc_mod_param(2, SC_MOD_DEST))
        #expect(dest.minValue == 1 && dest.defaultValue == 1)
        #expect(sc_param_choice_label(sc_mod_param(2, SC_MOD_DEST), 0) == nil)
        #expect(String(cString: sc_param_choice_label(sc_mod_param(2, SC_MOD_DEST), 1)) == "Speed")
    }

    @Test func modRateDescriptions() {
        var buf = [CChar](repeating: 0, count: 32)
        sc_describe_mod_rate(0.5, 1, &buf, 32)
        #expect(String(cString: buf).hasSuffix("loop"))
        sc_describe_mod_rate(0.5, 0, &buf, 32)
        #expect(String(cString: buf).hasSuffix("Hz"))
    }
}

@Suite struct LooperTests {
    @Test func recordThenLoopPlaysBack() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        let out = h.run(seconds: 0.5)
        let st = h.state()
        #expect(st.status == SC_TRACK_PLAYING)
        #expect(abs(st.lengthSeconds - 1.0) < 0.01)
        #expect(rms(out.l) > 0.05)
    }

    @Test func scopeFollowsTrackOutput() {
        let h = Harness()
        h.dryOnly()
        let n = Int(SC_SCOPE_SAMPLES)
        var buf = [Float](repeating: 0, count: n)
        #expect(sc_scope(h.engine, 0, &buf, 100_000) == SC_SCOPE_SAMPLES)
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.5)
        sc_scope(h.engine, 0, &buf, SC_SCOPE_SAMPLES)
        // Raw samples, not an envelope: the 440 Hz sine crosses zero upward ~19 times in 2048 samples.
        let rising = (1..<n).filter { buf[$0 - 1] <= 0 && buf[$0] > 0 }.count
        #expect((17...21).contains(rising))
        #expect(rms(buf) > 0.05)
        // Other tracks stay flat.
        sc_scope(h.engine, 1, &buf, SC_SCOPE_SAMPLES)
        #expect(buf.allSatisfy { $0 == 0 })
        h.command(SC_CMD_CLEAR)
        h.run(seconds: 0.3)
        sc_scope(h.engine, 0, &buf, SC_SCOPE_SAMPLES)
        #expect(rms(buf) < 1e-4)
    }

    @Test func clearSilencesTrack() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.2)
        h.command(SC_CMD_CLEAR)
        let out = h.run(seconds: 0.2)
        #expect(h.state().status == SC_TRACK_EMPTY)
        #expect(rms(out.l.suffix(4800)) < 1e-4)
    }

    @Test func copyPasteMovesSampleBetweenTracks() {
        let h = Harness()
        h.dryOnly(track: 1)
        h.recordSine(seconds: 1)
        h.run(seconds: 0.05)
        let frames = Int(sc_sample_frames(h.engine, 0))
        #expect(frames > 40_000)
        var l = [Float](repeating: 0, count: frames), r = l
        #expect(Int(sc_copy_sample(h.engine, 0, &l, &r, Int32(frames))) == frames)

        #expect(sc_paste_sample(h.engine, 1, l, r, Int32(frames)) == 1)
        #expect(sc_paste_pending(h.engine) == 1)
        #expect(sc_paste_sample(h.engine, 2, l, r, Int32(frames)) == 0) // one at a time
        h.run(seconds: 0.01)
        #expect(sc_paste_pending(h.engine) == 0)
        #expect(h.state(1).status == SC_TRACK_STOPPED)
        #expect(Int(sc_sample_frames(h.engine, 1)) == frames)
        var l2 = [Float](repeating: 0, count: frames), r2 = l2
        sc_copy_sample(h.engine, 1, &l2, &r2, Int32(frames))
        #expect(l2 == l && r2 == r)

        // Muting track 0 leaves only the pasted copy, which plays once started.
        h.set(SC_P_LEVEL, 0, track: 0)
        h.command(SC_CMD_PLAY, track: 1)
        let out = h.run(seconds: 0.5)
        #expect(rms(out.l.suffix(12_000)) > 0.1)

        // A second paste replaces the tape again (the staging buffer came back from the swap).
        let short = [Float](repeating: 0.25, count: 4800)
        #expect(sc_paste_sample(h.engine, 1, short, nil, 4800) == 1)
        h.run(seconds: 0.01)
        #expect(sc_sample_frames(h.engine, 1) == 4800)
        var back = [Float](repeating: 0, count: 4800)
        sc_copy_sample(h.engine, 1, &back, nil, 4800)
        #expect(back == short)
        // Track 0 kept its own tape.
        #expect(Int(sc_sample_frames(h.engine, 0)) == frames)
    }

    @Test func pastedTapeStartsFromStartCaliper() {
        // Restoring a project sets the calipers, then loads the tape: the first PLAY must start
        // from START, not from the beginning of the recording.
        let h = Harness()
        let frames = 48_000
        let ramp = (0..<frames).map { Float($0) / Float(frames) }
        h.set(SC_P_START, 0.5)
        h.run(seconds: 0.01) // audio already running: the calipers are current when the tape lands
        #expect(sc_paste_sample(h.engine, 0, ramp, nil, Int32(frames)) == 1)
        h.run(seconds: 0.01)
        #expect(abs(h.state().playhead - 0.5) < 0.01)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.01)
        let p = h.state().playhead
        #expect(p >= 0.5 && p < 0.53)
    }

    @Test(arguments: [0, 2]) // bars 0: closed by RECORD; 2: in whole bars, finishing on the bar line by itself
    func newTakeLoopsBetweenCalipersSetBeforeIt(bars: Int) {
        // Calipers left from an earlier take (CLEAR keeps the params): the new take plays inside them from the start.
        let h = Harness()
        h.set(SC_P_START, 0.5)
        h.set(SC_P_END, 0.75)
        h.set(SC_P_REC_BARS, Float(bars))
        h.command(SC_CMD_RECORD)
        h.run(seconds: bars == 0 ? 1.0 : 6.0, input: h.sine(440, 0.5))
        if bars == 0 { h.command(SC_CMD_RECORD) }
        h.run(seconds: 0.01)
        #expect(h.state().status == SC_TRACK_PLAYING)
        for _ in 0..<30 {
            h.run(seconds: 0.02)
            let ph = h.state().playhead
            #expect(ph >= 0.499 && ph <= 0.751)
        }
    }

    @Test func pasteClipsToCapacityAndIgnoresTinySamples() {
        let h = Harness(maxSeconds: 1)
        let cap = Int(sc_sample_capacity(h.engine))
        let big = [Float](repeating: 0.1, count: cap + 1000)
        #expect(sc_paste_sample(h.engine, 0, big, nil, Int32(big.count)) == 1)
        h.run(seconds: 0.01)
        #expect(Int(sc_sample_frames(h.engine, 0)) == cap)
        #expect(sc_paste_sample(h.engine, 0, big, nil, 10) == 1)
        h.run(seconds: 0.01)
        #expect(h.state(0).status == SC_TRACK_EMPTY)
    }

    @Test func overdubAddsMaterial() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_DUB_FEEDBACK, 1.0)
        h.recordSine(seconds: 0.5, amp: 0.1)
        let before = rms(h.run(seconds: 0.5).l)
        h.command(SC_CMD_RECORD) // overdub
        h.run(seconds: 0.5, input: h.sine(220, 0.3))
        #expect(h.state().status == SC_TRACK_OVERDUBBING)
        h.command(SC_CMD_RECORD) // back to play
        let after = rms(h.run(seconds: 0.5).l)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(after > before * 1.8)
    }

    @Test func stopFadesOutAndPlayResumes() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_BRAKE, 0)
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.1)
        h.command(SC_CMD_PLAY)
        let stopped = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(rms(stopped.l.suffix(2400)) < 1e-4)
        h.command(SC_CMD_PLAY)
        let resumed = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(rms(resumed.l) > 0.05)
    }

    @Test func pauseKeepsPositionStopRewinds() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.4)
        h.command(SC_CMD_PLAY) // pause: brakes, stays where it stopped
        h.run(seconds: 0.5)
        let paused = h.state().playhead
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 1)
        #expect(paused > 0.3)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.4)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(h.state().paused == 0)
        h.command(SC_CMD_STOP) // stop: brakes, then returns to the loop start
        h.run(seconds: 0.02)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead > 0.5) // still braking
        h.run(seconds: 0.5)
        #expect(h.state().playhead < 1e-3)
        let silent = h.run(seconds: 0.1)
        #expect(rms(silent.l) < 1e-4)
        h.command(SC_CMD_PLAY)
        let out = h.run(seconds: 0.1)
        #expect(rms(out.l) > 0.05)
        let ph = h.state().playhead // from the start, ramping up through the brake
        #expect(ph > 0.005 && ph < 0.1)
    }

    @Test func stopWhilePausedClearsPause() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.4)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.5)
        #expect(h.state().paused == 1)
        h.command(SC_CMD_STOP)
        h.run(seconds: 0.05)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead < 1e-3)
    }

    @Test func stopWhileRecordingLeavesLoopStopped() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_STOP)
        let out = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead < 1e-3)
        #expect(rms(out.l) < 1e-4)
    }

    @Test func reverseSpeedStillPlays() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_SPEED, -1)
        h.set(SC_P_END, 0.3)
        h.recordSine(seconds: 1.0)
        let out = h.run(seconds: 1.0)
        #expect(rms(out.l) > 0.05)
        #expect(out.l.allSatisfy { $0.isFinite })
    }

    @Test(arguments: [Float(1), -1])
    func playheadStaysBetweenCalipers(speed: Float) {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SPEED, speed)
        h.command(SC_CMD_RETRIGGER)
        h.run(seconds: 0.05)
        #expect(abs(h.state().loopStart - 0.25) < 1e-3)
        #expect(abs(h.state().loopLength - 0.25) < 1e-3)
        for _ in 0..<40 {
            h.run(seconds: 0.02)
            let ph = h.state().playhead
            #expect(ph >= 0.249 && ph <= 0.501)
        }
    }

    @Test func scrubFollowsFingerOutsideWindow() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SCRUB, 1)
        h.run(seconds: 0.05)
        // Touch outside the window: the head jumps there, and holding still is silent.
        sc_scrub(h.engine, 0, 1, 0.8, 0)
        h.run(seconds: 0.05)
        #expect(abs(h.state().playhead - 0.8) < 0.01)
        #expect(rms(h.run(seconds: 0.05).l) < 0.01)
        // Dragging sounds and the head follows.
        var moving = [Float]()
        for k in 1...20 {
            sc_scrub(h.engine, 0, 1, 0.8 - Float(k) * 0.005, 0)
            moving += h.run(seconds: 0.01).l
        }
        #expect(rms(moving) > 0.05)
        h.run(seconds: 0.2)
        #expect(abs(h.state().playhead - 0.7) < 0.01)
        // Release: the tape carries on and snaps back into the loop window.
        sc_scrub(h.engine, 0, 0, 0.7, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
    }

    @Test func scrubSoundsWhileStopped() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.3)
        #expect(h.state().status == SC_TRACK_STOPPED)
        var out = [Float]()
        for k in 0..<20 {
            sc_scrub(h.engine, 0, 1, 0.2 + Float(k) * 0.01, 0)
            out += h.run(seconds: 0.01).l
        }
        #expect(rms(out) > 0.05)
        sc_scrub(h.engine, 0, 0, 0.4, 0)
        h.run(seconds: 0.05)
        #expect(rms(h.run(seconds: 0.05).l) < 0.001)
    }

    /// Drags the finger at 1x tape speed with uneven touch events (~60 Hz) and measures how steady
    /// the pitch is: the spread of zero-crossing periods of the scrubbed 440 Hz sine, relative.
    func scrubPitchJitter(sendVelocity: Bool, velocityError: Float = 0) -> Double {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 2.0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY) // stopped: only the hand moves the tape
        h.run(seconds: 0.3)
        let v: Float = 0.5 // recordings per second = 1x on a 2 s recording
        var t = 0.0
        var out = [Float]()
        var k = 0
        while t < 1.0 {
            let err = k % 2 == 0 ? velocityError : -velocityError // a noisy velocity estimate
            sc_scrub(h.engine, 0, 1, 0.1 + v * Float(t), sendVelocity ? v * (1 + err) : 0)
            let frames = k % 3 == 0 ? 1000 : 700 // uneven delivery, ~60 Hz average
            out += h.run(seconds: (Double(frames) + 0.5) / h.sampleRate).l
            t += Double(frames) / h.sampleRate
            k += 1
        }
        // Zero-crossing periods after the glide settled.
        var periods = [Double]()
        var last: Double?
        let start = Int(0.2 * h.sampleRate)
        for i in start..<(out.count - 1) where out[i] <= 0 && out[i + 1] > 0 {
            let x = Double(i) + Double(-out[i] / (out[i + 1] - out[i]))
            if let l = last { periods.append(x - l) }
            last = x
        }
        let mean = periods.reduce(0, +) / Double(periods.count)
        let sd = sqrt(periods.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(periods.count))
        #expect(abs(mean - h.sampleRate / 440) < 2) // about 1x
        return sd / mean
    }

    @Test func scrubPitchIsSteady() {
        let withVelocity = scrubPitchJitter(sendVelocity: true)
        let noisyVelocity = scrubPitchJitter(sendVelocity: true, velocityError: 0.15)
        let positionsOnly = scrubPitchJitter(sendVelocity: false)
        print("scrub pitch jitter: velocity \(withVelocity), noisy velocity \(noisyVelocity), positions only \(positionsOnly)")
        // Chasing positions alone (the first version) measured ~22% here.
        #expect(withVelocity < 0.002)
        #expect(noisyVelocity < 0.015)
        #expect(positionsOnly < 0.02)
    }

    @Test func scrubIgnoredWhenOff() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.run(seconds: 0.05)
        sc_scrub(h.engine, 0, 1, 0.9, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
    }

    @Test func scrubInChopPlaysTapeUnderFinger() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SCRUB, 1)
        h.run(seconds: 0.1)
        var out = [Float]()
        for k in 0..<20 {
            sc_scrub(h.engine, 0, 1, 0.7 + Float(k) * 0.005, 0)
            out += h.run(seconds: 0.01).l
        }
        #expect(rms(out) > 0.05)
        #expect(h.state().playhead > 0.6) // beyond the right caliper
        sc_scrub(h.engine, 0, 0, 0.8, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
        #expect(rms(h.run(seconds: 0.2).l) > 0.05) // slice triggers resume
    }

    @Test func scrubInGrainSpawnsAtFinger() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_GRAIN_SPRAY, 0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY) // stopped: the held finger still sounds
        h.run(seconds: 0.3)
        sc_scrub(h.engine, 0, 1, 0.8, 0)
        h.run(seconds: 0.2)
        #expect(rms(h.run(seconds: 0.2).l) > 0.02)
        #expect(abs(h.state().grainCenter - 0.8) < 0.01)
        var pos = [Float](repeating: 0, count: Int(SC_MAX_GRAINS))
        let n = Int(sc_grain_positions(h.engine, 0, &pos, SC_MAX_GRAINS))
        #expect(n > 0)
        // Grains spawn at 0.8 and drift at most one grain length (120 ms of a 1 s loop).
        #expect(pos.prefix(n).allSatisfy { $0 >= 0.79 && $0 <= 0.93 })
    }

    @Test func crossedCalipersAreOrdered() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.8)
        h.set(SC_P_END, 0.6)
        h.run(seconds: 0.01)
        #expect(abs(h.state().loopStart - 0.6) < 1e-3)
        #expect(abs(h.state().loopLength - 0.2) < 1e-3)
    }

    @Test func resampleRecordsMasterOutput() {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        h.recordSine(seconds: 0.5, track: 0)
        h.set(SC_P_REC_SOURCE, 1, track: 1)
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.5)
        h.command(SC_CMD_RECORD, track: 1)
        h.command(SC_CMD_CLEAR, track: 0)
        let out = h.run(seconds: 0.5)
        #expect(h.state(1).status == SC_TRACK_PLAYING)
        #expect(rms(out.l) > 0.02)
    }

    /// iOS hands us 240-frame buffers (5 ms at 48 kHz), which end on a partial 32-frame block.
    /// The resampled recording must still be a clean, contiguous copy of the master.
    @Test(arguments: [240, 256, 100])
    func resampleIsContiguousWithOddBufferSizes(chunk: Int) {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        h.command(SC_CMD_RECORD, track: 0)
        h.run(seconds: 0.5, chunk: chunk, input: h.sine(440, 0.5))
        h.command(SC_CMD_RECORD, track: 0)
        h.set(SC_P_REC_SOURCE, 1, track: 1)
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.5, chunk: chunk)
        h.command(SC_CMD_RECORD, track: 1)
        h.command(SC_CMD_CLEAR, track: 0)
        let out = h.run(seconds: 0.4, chunk: chunk).l
        let body = Array(out[2400..<18000]) // skip the loop start, stay clear of the wrap
        #expect(rms(body) > 0.02)
        // A 440 Hz sine's second difference is tiny; stale samples spliced in are not.
        var maxD2: Float = 0
        for i in 1..<(body.count - 1) { maxD2 = max(maxD2, abs(body[i + 1] - 2 * body[i] + body[i - 1])) }
        #expect(maxD2 < 0.01)
    }

    /// Overdubbing a track from resample must not feed its own output back into itself (runaway feedback):
    /// the loop decays by the dub feedback each pass instead of growing.
    @Test func resampleOverdubExcludesOwnOutput() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5, track: 0, amp: 0.3)
        let original = rms(Array(h.run(seconds: 0.4).l[2400...]))
        h.set(SC_P_REC_SOURCE, 1)
        h.command(SC_CMD_RECORD) // loop -> overdub
        h.run(seconds: 2.5) // five passes
        h.command(SC_CMD_RECORD) // overdub -> loop
        let after = rms(Array(h.run(seconds: 0.4).l[2400...]))
        #expect(after < original * 0.7, "\(after) vs \(original)")
    }

    /// With the speaker duck on at its deepest, a mic overdub all but silences the output (and only then); a resample
    /// overdub doesn't.
    @Test func micOverdubMutesOutput() {
        let h = Harness()
        h.dryOnly()
        sc_set_mute_on_mic_overdub(h.engine, 1)
        h.set(SC_G_REC_DUCK, -60)
        h.recordSine(seconds: 0.5, amp: 0.3)
        #expect(rms(h.run(seconds: 0.2).l) > 0.05)
        h.command(SC_CMD_RECORD) // loop -> overdub (mic)
        let dub = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 1)
        #expect(rms(Array(dub[960...])) < 1e-3)
        h.command(SC_CMD_RECORD) // overdub -> loop
        let after = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 0)
        #expect(rms(Array(after[2400...])) > 0.05)

        h.set(SC_P_REC_SOURCE, 1)
        h.command(SC_CMD_RECORD) // resample overdub: stays audible
        #expect(rms(Array(h.run(seconds: 0.2).l[960...])) > 0.02)
        h.command(SC_CMD_RECORD)

        // Recording another track from the mic mutes the playing ones too, then they come back.
        h.set(SC_P_REC_SOURCE, 0)
        h.command(SC_CMD_RECORD, track: 1)
        let rec = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 1)
        #expect(rms(Array(rec[960...])) < 1e-3)
        h.command(SC_CMD_RECORD, track: 1)
        h.set(SC_P_LEVEL, 0, track: 1) // only hear track 0
        #expect(rms(Array(h.run(seconds: 0.3).l[2400...])) > 0.05)

        sc_set_mute_on_mic_overdub(h.engine, 0)
        h.command(SC_CMD_RECORD) // mute off: mic overdub stays audible
        #expect(rms(Array(h.run(seconds: 0.2).l[960...])) > 0.02)
    }

    /// The record duck lowers the output by its depth during a mic overdub; switched off, the output stays at full level.
    @Test func micOverdubDucksOutput() {
        let h = Harness()
        h.dryOnly()
        sc_set_mute_on_mic_overdub(h.engine, 1)
        h.set(SC_G_REC_DUCK, -20)
        h.recordSine(seconds: 0.5, amp: 0.3)
        let full = rms(Array(h.run(seconds: 0.4).l[2400...]))
        h.command(SC_CMD_RECORD) // loop -> overdub (mic, silent input)
        let ducked = rms(Array(h.run(seconds: 0.3).l[2400...]))
        #expect(sc_output_muted(h.engine) == 1)
        #expect(abs(ducked / full - 0.1) < 0.02, "\(ducked) vs \(full)")
        h.command(SC_CMD_RECORD) // overdub -> loop: back up (the overdub's feedback has faded the loop a little)
        let back = rms(Array(h.run(seconds: 0.4).l[2400...]))
        #expect(sc_output_muted(h.engine) == 0)
        #expect(back > ducked * 5, "\(back) vs \(ducked)")

        h.set(SC_G_REC_DUCK_ON, 0)
        h.command(SC_CMD_RECORD) // overdub with the duck off: no duck
        let unducked = rms(Array(h.run(seconds: 0.3).l[2400...]))
        #expect(sc_output_muted(h.engine) == 0)
        #expect(unducked > back * 0.8, "\(unducked) vs \(back)")
        h.command(SC_CMD_RECORD)
    }

    /// At default levels a resampled loop plays back as loud as its source, generation after generation.
    @Test func resampleKeepsLoudness() {
        let h = Harness()
        for t: Int32 in 0..<3 { h.dryOnly(track: t) }
        h.recordSine(seconds: 0.5, track: 0, amp: 0.3)
        let original = rms(Array(h.run(seconds: 0.4).l[2400...]))
        var source: Int32 = 0
        for dest: Int32 in 1...2 {
            h.set(SC_P_REC_SOURCE, 1, track: dest)
            h.command(SC_CMD_RECORD, track: dest)
            h.run(seconds: 0.5)
            h.command(SC_CMD_RECORD, track: dest)
            h.command(SC_CMD_CLEAR, track: source)
            let gen = rms(Array(h.run(seconds: 0.4).l[2400...]))
            #expect(abs(20 * log10(gen / original)) < 0.5, "generation \(dest): \(gen) vs \(original)")
            source = dest
        }
    }
}

@Suite struct ModeTests {
    @Test func chopAtDefaultsMatchesLoop() {
        func render(_ mode: SCPlayMode) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.set(SC_P_MODE, Float(mode.rawValue))
            h.recordSine(seconds: 1.0)
            return h.run(seconds: 2.0).l // two loops, crossing every slice boundary and the wrap
        }
        let loop = render(SC_MODE_LOOP), chop = render(SC_MODE_CHOP)
        let skip = 240 // the first slice's 1.5 ms fade-in
        let maxDiff = zip(loop[skip...], chop[skip...]).map { abs($0 - $1) }.max() ?? 1
        #expect(maxDiff < 1e-3)
        #expect(rms(chop) > 0.1)
    }

    /// Fwd order at 1x must sound like the tape whatever the slice count is.
    @Test(arguments: [1, 3, 4, 5, 16])
    func chopFwdIgnoresSliceCount(slices: Int) {
        func render(_ mode: SCPlayMode) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.set(SC_P_MODE, Float(mode.rawValue))
            h.set(SC_P_SLICES, Float(slices))
            h.recordSine(seconds: 1.0)
            return h.run(seconds: 2.0).l
        }
        let loop = render(SC_MODE_LOOP), chop = render(SC_MODE_CHOP)
        let skip = 240
        let maxDiff = zip(loop[skip...], chop[skip...]).map { abs($0 - $1) }.max() ?? 1
        #expect(maxDiff < 1e-3)
    }

    @Test func chopTriggersManySlices() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_CHOP.rawValue))
        h.set(SC_P_ORDER, 2) // random
        var seen = Set<Int32>()
        var energy: [Float] = []
        for _ in 0..<40 {
            energy += h.run(seconds: 0.05).l
            seen.insert(h.state().currentSlice)
        }
        #expect(seen.count >= 4)
        #expect(rms(energy) > 0.03)
    }

    /// Starting from a stop, the tape spins up through BRAKE: the first slice must still play once it gets going.
    @Test func chopPlaysFirstSliceAfterSpinUp() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_MODE, Float(SC_MODE_CHOP.rawValue))
        h.recordSine(seconds: 1.0)
        h.command(SC_CMD_STOP)
        h.run(seconds: 1.0)
        #expect(h.state().playhead < 1e-3)
        h.set(SC_P_BRAKE, 0.2)
        h.command(SC_CMD_PLAY)
        let first = h.run(seconds: 0.1).l // still in slice 1 of 8 (the tape is spinning up)
        #expect(h.state().playhead < 0.125)
        let chop = h.state().chopPlayhead // the sounding slice is the first, not whatever sounded before the stop
        #expect(chop >= 0 && chop < 0.125)
        #expect(rms(first.suffix(2400)) > 0.05)
    }

    /// A freshly loaded tape (as when opening a project): PLAY through BRAKE starts with the first slice.
    @Test func chopPlaysFirstSliceOfLoadedTape() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_MODE, Float(SC_MODE_CHOP.rawValue))
        h.set(SC_P_BRAKE, 0.2)
        let n = 48_000
        let tone = (0..<n).map { 0.5 * Float(sin(2 * Double.pi * 440 * Double($0) / 48_000)) }
        tone.withUnsafeBufferPointer { _ = sc_paste_sample(h.engine, 0, $0.baseAddress, $0.baseAddress, Int32(n)) }
        h.run(seconds: 0.01)
        h.command(SC_CMD_PLAY)
        let first = h.run(seconds: 0.1).l
        #expect(h.state().playhead < 0.125)
        let chop = h.state().chopPlayhead
        #expect(chop >= 0 && chop < 0.125)
        #expect(rms(first.suffix(2400)) > 0.05)
    }

    /// RMS of each of the 8 slices of the second loop pass (1 s loop at 1x, default 8 slices).
    private func chopSliceEnvelope(attack: Float = 0) -> [[Float]] {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_MODE, Float(SC_MODE_CHOP.rawValue))
        h.set(SC_P_ATTACK, attack)
        h.recordSine(seconds: 1.0)
        h.run(seconds: 1.0)
        let out = h.run(seconds: 1.0).l
        let slice = out.count / 8
        return (0..<8).map { i in
            let s = Array(out[(i * slice)..<((i + 1) * slice)])
            let q = s.count / 4
            return (0..<4).map { rms(s[($0 * q)..<(($0 + 1) * q)]) }
        }
    }

    @Test func chopAttackFadesSlicesIn() {
        let quarters = chopSliceEnvelope(attack: 1)
        for q in quarters.dropFirst() {
            #expect(q[0] < q[1] && q[1] < q[2] && q[2] < q[3])
        }
        // Defaults stay flat across the slice.
        for q in chopSliceEnvelope().dropFirst() {
            #expect(abs(q[0] - q[3]) < 0.02)
        }
    }

    @Test func grainModeSpawnsGrains() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue))
        h.set(SC_P_GRAIN_DENSITY, 40)
        let out = h.run(seconds: 0.3)
        var pos = [Float](repeating: 0, count: Int(SC_MAX_GRAINS))
        let count = sc_grain_positions(h.engine, 0, &pos, SC_MAX_GRAINS)
        #expect(count > 0)
        #expect(rms(out.l) > 0.02)
    }

    @Test func grainSpawnsAreReportedOnce() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue))
        h.set(SC_P_GRAIN_POS, 0.5)
        h.set(SC_P_GRAIN_SPRAY, 0.2)
        h.set(SC_P_GRAIN_SIZE, 200)
        h.set(SC_P_GRAIN_DENSITY, 40)
        var seen: UInt32 = 0
        var out = [SCGrainSpawn](repeating: SCGrainSpawn(), count: Int(SC_GRAIN_HISTORY))
        _ = sc_grain_spawns(h.engine, 0, &seen, nil, 0) // catch up
        h.run(seconds: 0.5)
        let n = Int(sc_grain_spawns(h.engine, 0, &seen, &out, SC_GRAIN_HISTORY))
        #expect(n >= 18 && n <= 22) // 40 a second
        // Around POS within the spray (±10% of the window), each sounding for SIZE.
        #expect(out.prefix(n).allSatisfy { abs($0.position - 0.5) <= 0.101 && abs($0.seconds - 0.2) < 0.001 })
        #expect(sc_grain_spawns(h.engine, 0, &seen, &out, SC_GRAIN_HISTORY) == 0) // nothing new
        // Fallen behind: only the newest SC_GRAIN_HISTORY come back.
        h.set(SC_P_GRAIN_DENSITY, 120)
        h.run(seconds: 1.0)
        #expect(sc_grain_spawns(h.engine, 0, &seen, &out, SC_GRAIN_HISTORY) == SC_GRAIN_HISTORY)
    }

    /// With SCAN gone, an LFO on POS is how the spawn point travels.
    @Test func lfoOnPosMovesTheSpawnPoint() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue))
        h.set(SC_P_GRAIN_POS, 0.5)
        h.set(sc_mod_param(0, SC_MOD_ON), 1)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.8)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_GRAIN_POS))
        var centers: [Float] = []
        for _ in 0..<40 {
            _ = h.run(seconds: 0.05)
            centers.append(h.state().grainCenter)
        }
        #expect(centers.max()! - centers.min()! > 0.2)
        #expect(sc_get_param(h.engine, 0, SC_P_GRAIN_POS) == 0.5) // the knob stays put
    }

    @Test func grainPitchFollowsTapeSpeed() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue))
        h.set(SC_P_GRAIN_DENSITY, 30)
        h.set(SC_P_GRAIN_SIZE, 100)
        h.set(SC_P_SPEED, 0.5)
        _ = h.run(seconds: 0.2)
        let out = h.run(seconds: 0.5)
        // Half speed puts the recorded 440 Hz sine an octave down.
        #expect(power(out.l, 220, h.sampleRate) > 10 * power(out.l, 440, h.sampleRate))
    }

    @Test func insertFxDefaultsAreTransparent() {
        func render(_ setup: (Harness) -> Void) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 0.5)
            setup(h)
            return h.run(seconds: 0.3).l
        }
        let plain = render { _ in }
        let touched = render { h in
            // Explicitly at "off" values, plus a ring carrier that must not sound at zero mix.
            h.set(SC_P_CRUSH_BITS, 16)
            h.set(SC_P_CRUSH_RATE, 48_000)
            h.set(SC_P_RING_FREQ, 37)
            h.set(SC_P_RING_MIX, 0)
            // Modulation fx with every other knob moved, still at zero mix.
            h.set(SC_P_PHASER_RATE, 3)
            h.set(SC_P_PHASER_DEPTH, 1)
            h.set(SC_P_PHASER_FEEDBACK, 1)
            h.set(SC_P_PHASER_MIX, 0)
            h.set(SC_P_CHORUS_RATE, 4)
            h.set(SC_P_CHORUS_DEPTH, 1)
            h.set(SC_P_CHORUS_MIX, 0)
        }
        #expect(zip(plain, touched).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func bitcrusherAddsHarmonicsAndImages() {
        func render(bits: Float, rate: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_CRUSH_BITS, bits)
            h.set(SC_P_CRUSH_RATE, rate)
            h.set(SC_P_CRUSH_MIX, 1)
            _ = h.run(seconds: 0.05)
            return h.run(seconds: 0.5).l
        }
        let sr = 48_000.0
        let clean = render(bits: 16, rate: 48_000)
        // 2 bits squares the sine off: strong odd harmonics.
        let crushed = render(bits: 2, rate: 48_000)
        #expect(power(crushed, 1320, sr) / power(crushed, 440, sr) > 100 * power(clean, 1320, sr) / power(clean, 440, sr))
        // Holding at 4.8 kHz mirrors the 440 Hz tone around the hold rate (4360 Hz).
        let held = render(bits: 16, rate: 4_800)
        #expect(power(held, 4360, sr) > 100 * power(clean, 4360, sr))
    }

    @Test func ringModShiftsToSidebands() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_RING_FREQ, 100)
        h.set(SC_P_RING_MIX, 1)
        _ = h.run(seconds: 0.05)
        let out = h.run(seconds: 0.5).l
        // 440 Hz × 100 Hz carrier → 340 + 540 Hz, with the original 440 gone.
        let original = power(out, 440, h.sampleRate)
        #expect(power(out, 340, h.sampleRate) > 20 * original)
        #expect(power(out, 540, h.sampleRate) > 20 * original)
    }

    @Test func phaserSweepsNotchesThroughTone() {
        func blockLevels(mix: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_PHASER_RATE, 1)
            h.set(SC_P_PHASER_DEPTH, 1)
            h.set(SC_P_PHASER_FEEDBACK, 0.5)
            h.set(SC_P_PHASER_MIX, mix)
            _ = h.run(seconds: 0.05)
            let out = h.run(seconds: 1.0).l
            return stride(from: 0, to: out.count - 480, by: 480).map { rms(out[$0..<$0 + 480]) }
        }
        // A steady 440 Hz tone gets louder and quieter as the notches sweep across it.
        let dry = blockLevels(mix: 0)
        let wet = blockLevels(mix: 1)
        #expect(dry.max()! / dry.min()! < 1.2)
        #expect(wet.max()! / wet.min()! > 5)
    }

    @Test func chorusModulatesPitchAndWidensStereo() {
        func render(mix: Float) -> (l: [Float], r: [Float]) {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_CHORUS_RATE, 2)
            h.set(SC_P_CHORUS_DEPTH, 1)
            h.set(SC_P_CHORUS_MIX, mix)
            _ = h.run(seconds: 0.05)
            return h.run(seconds: 0.5)
        }
        let clean = render(mix: 0)
        // Full wet = vibrato: the 440 Hz line spreads into sidebands but the level stays.
        let wet = render(mix: 1)
        #expect(power(wet.l, 440, 48_000) < 0.3 * power(clean.l, 440, 48_000))
        #expect(rms(wet.l) > 0.7 * rms(clean.l))
        // L and R sweep a quarter cycle apart.
        let diff = zip(wet.l, wet.r).map { $0 - $1 }
        #expect(rms(diff) > 0.1 * rms(wet.l))
    }

    func renderPitch(shift: Float, interval: Float = 7, direction: Float = 0, double: Float, mix: Float)
        -> (l: [Float], r: [Float])
    {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_PITCH_SHIFT, shift)
        h.set(SC_P_PITCH_INTERVAL, interval)
        h.set(SC_P_PITCH_DIRECTION, direction)
        h.set(SC_P_PITCH_DOUBLE, double)
        h.set(SC_P_PITCH_MIX, mix)
        _ = h.run(seconds: 0.1)
        return h.run(seconds: 0.5)
    }

    @Test func pitchShiftMovesTheTone() {
        let semitone = pow(2.0, 1.0 / 12.0)
        let dry = rms(renderPitch(shift: 0, double: 0, mix: 0).l)
        for shift in [12, 7, -5, -12] {
            let out = renderPitch(shift: Float(shift), double: 0, mix: 1).l
            // A pure tone comes out as lines a grain rate apart (up to ~25 Hz) around the shifted pitch.
            let shifted = bandPower(out, 440 * pow(semitone, Double(shift)), 48_000, width: 14)
            #expect(shifted > 50 * power(out, 440, 48_000), "shift \(shift)")
            #expect(rms(out) > 0.8 * dry && rms(out) < 1.2 * dry, "shift \(shift)")
        }
    }

    @Test func pitchShiftAtZeroIsDryAndMixZeroIsOff() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        _ = h.run(seconds: 0.1)
        let plain = h.run(seconds: 0.3).l
        for (shift, mix) in [(Float(0), Float(1)), (12, 0)] {
            let out = renderPitch(shift: shift, double: 0, mix: mix)
            #expect(rms(out.l) > 0.95 * rms(plain) && rms(out.l) < 1.05 * rms(plain), "shift \(shift) mix \(mix)")
            #expect(power(out.l, 440, 48_000) > 1_000 * power(out.l, 880, 48_000))
        }
    }

    @Test func doublerAddsTheIntervalWithStereoWidth() {
        let fifth = 440 * pow(2.0, 7.0 / 12.0)
        let out = renderPitch(shift: 0, interval: 7, double: 1, mix: 1)
        // The input itself plus a fifth above, about as loud as each other.
        let root = power(out.l, 440, 48_000), harmony = bandPower(out.l, fifth, 48_000)
        #expect(harmony > 0.2 * root && harmony < 5 * root)
        #expect(harmony > 50 * power(out.l, 550, 48_000))
        // L and R doublers are detuned apart.
        let diff = zip(out.l, out.r).map { $0 - $1 }
        #expect(rms(diff) > 0.05 * rms(out.l))

        let octaveDown = renderPitch(shift: 12, interval: 12, direction: 1, double: 1, mix: 1).l
        let up = bandPower(octaveDown, 880, 48_000, width: 14), down = bandPower(octaveDown, 440, 48_000)
        #expect(up > 0.2 * down && down > 0.2 * up)
    }

    @Test func doublerDirectionPicksVoicesAboveBelowOrBoth() {
        let fifthUp = 440 * pow(2.0, 7.0 / 12.0), fifthDown = 440 * pow(2.0, -7.0 / 12.0)
        func voices(_ direction: Float) -> (up: Double, down: Double, root: Double) {
            let out = renderPitch(shift: 0, interval: 7, direction: direction, double: 1, mix: 1).l
            // The lower voice's splices come half as often: its lines sit closer together.
            return (bandPower(out, fifthUp, 48_000, width: 14), bandPower(out, fifthDown, 48_000, width: 8),
                    power(out, 440, 48_000))
        }
        let up = voices(0), down = voices(1), both = voices(2)
        #expect(up.up > 20 * up.down)
        #expect(down.down > 20 * down.up)
        #expect(both.up > 0.2 * both.root && both.down > 0.2 * both.root)
        // Voices are normalised to about one voice's level: the root's power goes from 1/2 (with
        // one doubler) to 1/3 (with two).
        #expect(both.root > 0.55 * up.root && both.root < 0.8 * up.root)
    }

    @Test func pitchShiftHasNoClicksWhenShiftChanges() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_PITCH_MIX, 1)
        h.set(SC_P_PITCH_DOUBLE, 0)
        let before = h.run(seconds: 0.2).l
        let steady = zip(before.dropFirst(), before).map { abs($0 - $1) }.max()!
        var outs: [Float] = []
        for shift: Float in [0, 7, 7, -12, 0, 24] {
            h.set(SC_P_PITCH_SHIFT, shift)
            outs += h.run(seconds: 0.15).l
        }
        let jump = zip(outs.dropFirst(), outs).map { abs($0 - $1) }.max()!
        // Two octaves up moves 4x as fast per sample as the dry tone; anything far beyond that is a step.
        #expect(jump < 5 * steady)
    }

    @Test func fxOrderRoundTrips() {
        var seen = Set<[Int32]>()
        for code in 0..<Int32(SC_FX_ORDER_COUNT) {
            var order = [Int32](repeating: -1, count: Int(SC_NUM_INSERTS))
            sc_fx_order_decode(code, &order)
            #expect(Set(order) == Set(0..<Int32(SC_NUM_INSERTS)))
            #expect(sc_fx_order_encode(order) == code)
            seen.insert(order)
        }
        #expect(seen.count == Int(SC_FX_ORDER_COUNT))
        var first = [Int32](repeating: -1, count: Int(SC_NUM_INSERTS))
        sc_fx_order_decode(0, &first)
        #expect(first == [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP]
            .map { Int32($0.rawValue) })
        #expect(sc_fx_order_encode([0, 0, 1, 2, 3]) == -1)
        #expect(sc_fx_order_encode([0, 1, 2, 3, 9]) == -1)
    }

    @Test func crushMixZeroIsDry() {
        func render(_ setup: (Harness) -> Void) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 0.5)
            setup(h)
            return h.run(seconds: 0.3).l
        }
        let plain = render { h in _ = h.run(seconds: 0.1) }
        let off = render { h in
            h.set(SC_P_CRUSH_BITS, 2)
            h.set(SC_P_CRUSH_RATE, 2_000)
            h.set(SC_P_CRUSH_MIX, 0)
            _ = h.run(seconds: 0.1)
        }
        #expect(zip(plain, off).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func filterMixBlendsDryAndFiltered() {
        func level(mix: Float) -> Float {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_FILTER, -0.9) // low-pass around 50 Hz: the 440 Hz tone nearly gone
            h.set(SC_P_FILTER_MIX, mix)
            _ = h.run(seconds: 0.1)
            return rms(h.run(seconds: 0.3).l)
        }
        let dry = level(mix: 0), half = level(mix: 0.5), wet = level(mix: 1)
        #expect(wet < 0.1 * dry)
        #expect(half > 2 * wet && half < 0.9 * dry)
    }

    @Test func fxOrderChangesTheSound() {
        func harmonicRatio(_ order: [SCInsert]) -> Double {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_CRUSH_BITS, 2)
            h.set(SC_P_CRUSH_MIX, 1)
            h.set(SC_P_FILTER, -0.5) // low-pass around 700 Hz
            h.set(SC_P_FILTER_MIX, 1)
            let rest = (0..<SC_NUM_INSERTS).map { SCInsert(rawValue: UInt32($0)) }.filter { !order.contains($0) }
            let code = sc_fx_order_encode((order + rest).map { Int32($0.rawValue) })
            h.set(SC_P_FX_ORDER, Float(code))
            _ = h.run(seconds: 0.1)
            let out = h.run(seconds: 0.5).l
            return power(out, 1320, h.sampleRate) / power(out, 440, h.sampleRate)
        }
        // Filtering after the crusher removes its harmonics; crushing after the filter puts them back.
        #expect(harmonicRatio([SC_FX_FILTER, SC_FX_CRUSH]) > 20 * harmonicRatio([SC_FX_CRUSH, SC_FX_FILTER]))
    }

    @Test func fxOrderChangeDucksWithoutClicks() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_PHASER_MIX, 0.5)
        h.set(SC_P_CHORUS_MIX, 0.5)
        let before = h.run(seconds: 0.2).l
        let steadyJump = zip(before.dropFirst(), before).map { abs($0 - $1) }.max()!
        h.set(SC_P_FX_ORDER, 77)
        let during = h.run(seconds: 0.2).l
        // A cut to silence, an unfaded swap, or a delay line reading across old- and new-order audio
        // steps by a good part of the signal's amplitude, several times the steady sample-to-sample
        // change of either order. (Feedback fx settling into the new order can move a little faster
        // than steady state, so allow some headroom.)
        let after = during[2_400...]
        let steadyAfter = zip(after.dropFirst(), after).map { abs($0 - $1) }.max()!
        let swap = during[..<2_400]
        let jump = zip(swap.dropFirst(), swap).map { abs($0 - $1) }.max()!
        #expect(jump < 2 * max(steadyJump, steadyAfter))
        // The duck reaches silence briefly, then the sound comes back.
        let blocks = stride(from: 0, to: 4_800, by: 48).map { rms(during[$0..<$0 + 48]) }
        #expect(blocks.min()! < 0.05 * rms(before))
        #expect(rms(during[4_800...]) > 0.8 * rms(before))
    }

    @Test func lfoDepthIsFineNearZero() {
        let depth = sc_mod_param(0, SC_MOD_DEPTH)
        #expect(sc_param_info(depth).minValue == 0)
        #expect(abs(sc_norm_to_param(depth, 0.5) - 0.25) < 1e-4)
    }

    // A tape-synced LFO on speed used to slow its own clock and stall the tape at the bottom of
    // its swing (speed 0). It must keep sweeping through slow and reverse.
    @Test func syncedSpeedLfoDoesNotStall() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        h.set(sc_mod_param(0, SC_MOD_SHAPE), 0) // sine
        h.set(sc_mod_param(0, SC_MOD_SYNC), 1)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.6) // +-0.36 normalized: +-1.44x around 1x
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_SPEED))
        var speeds: [Float] = []
        for _ in 0..<200 {
            h.run(seconds: 0.03)
            speeds.append(sc_effective_param(h.engine, 0, SC_P_SPEED))
        }
        // Every second of the last half keeps swinging between fast forward and reverse.
        for chunk in stride(from: 100, through: 167, by: 33) {
            let s = speeds[chunk..<chunk + 33]
            #expect(s.max()! > 1.5)
            #expect(s.min()! < 0)
        }
    }

    // START swept by an LFO stays between the recording's start and the END caliper, and END
    // between START and the recording's end.
    @Test func caliperModulationStaysInsideOtherCaliper() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        h.set(SC_P_START, 0.2)
        h.set(SC_P_END, 0.6)
        h.set(sc_mod_param(0, SC_MOD_SHAPE), 0)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.7)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 1)
        for (dest, lo, hi) in [(SC_P_START, Float(0), Float(0.6)), (SC_P_END, Float(0.2), Float(1))] {
            h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: dest))
            var seen: [Float] = []
            for _ in 0..<60 {
                h.run(seconds: 0.011)
                seen.append(sc_effective_param(h.engine, 0, dest))
            }
            #expect(seen.min()! >= lo - 1e-5)
            #expect(seen.max()! <= hi + 1e-5)
            #expect(seen.min()! < lo + 0.02 && seen.max()! > hi - 0.02) // uses the whole span
        }
    }

    /// Largest output step relative to a clean playback's, with a synced LFO on START.
    func startModulationRoughness(depth: Float, shape: Float) -> Float {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_SEND_REVERB, 0)
        h.recordSine(seconds: 1.0)
        h.set(sc_mod_param(0, SC_MOD_SHAPE), shape)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 1)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.2) // 1 cycle per loop
        h.set(sc_mod_param(0, SC_MOD_DEPTH), depth)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_START))
        _ = h.run(seconds: 0.2)
        let out = h.run(seconds: 3)
        var worst: Float = 0
        for i in 2..<out.l.count { // second difference: big where the waveform kinks or jumps
            worst = max(worst, abs(out.l[i] - 2 * out.l[i - 1] + out.l[i - 2]))
        }
        return worst
    }

    // Deep start modulation moves the caliper faster than the tape. The head must keep its
    // pitch (it plays on into the window) rather than being dragged along (a chirp).
    @Test func deepStartModulationKeepsPitch() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(sc_mod_param(0, SC_MOD_SHAPE), 0)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 1)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.5) // 4 cycles per loop: the caliper outruns the tape
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.8)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_START))
        _ = h.run(seconds: 0.2)
        let out = h.run(seconds: 3).l
        // Zero crossings per 20 ms: a 440 Hz sine has ~17.6; a 2x chirp would be ~35.
        var most = 0
        for start in stride(from: 0, to: out.count - 960, by: 240) {
            var c = 0
            for i in start + 1..<start + 960 where (out[i - 1] < 0) != (out[i] < 0) { c += 1 }
            most = max(most, c)
        }
        #expect(most <= 22)
    }

    @Test func startModulationIsSmooth() {
        // A 440 Hz sine at 0.5 has a second difference of ~0.0021 at 1x; pushed by the caliper
        // up to a few times faster. Jumps or zipper steps are an order of magnitude more.
        #expect(startModulationRoughness(depth: 0.5, shape: 0) < 0.03) // sine: the caliper pushes the head
        #expect(startModulationRoughness(depth: 0.5, shape: 4) < 0.03) // square: crossfaded jumps
    }

    @Test func lfoModulatesDestination() {
        let h = Harness()
        h.dryOnly()
        h.set(sc_mod_param(0, SC_MOD_SHAPE), 4) // square
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.6)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.8)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_LEVEL))
        h.recordSine(seconds: 0.5)
        var levels = Set<Float>()
        for _ in 0..<30 {
            h.run(seconds: 0.03)
            levels.insert((sc_effective_param(h.engine, 0, SC_P_LEVEL) * 100).rounded())
        }
        #expect(levels.count >= 2)
    }

    /// Sets LFO `slot` to a free-running sine with `rate`/`depth` aimed at `dest`.
    func setLFO(_ h: Harness, _ slot: Int32, rate: Float, depth: Float, dest: SCParamID) {
        h.set(sc_mod_param(slot, SC_MOD_SHAPE), 0)
        h.set(sc_mod_param(slot, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(slot, SC_MOD_RATE), rate)
        h.set(sc_mod_param(slot, SC_MOD_DEPTH), depth)
        h.set(sc_mod_param(slot, SC_MOD_DEST), destIndex(of: dest))
    }

    @Test func lfoRateAndDepthAreDestinations() {
        for slot: Int32 in 0..<Int32(SC_NUM_MODS) {
            #expect(destIndex(of: sc_mod_param(slot, SC_MOD_RATE)) > 0)
            #expect(destIndex(of: sc_mod_param(slot, SC_MOD_DEPTH)) > 0)
            #expect(destIndex(of: sc_mod_param(slot, SC_MOD_DEST)) == 0)
            #expect(destIndex(of: sc_mod_param(slot, SC_MOD_SHAPE)) == 0)
        }
    }

    // LFO 1 has no depth of its own; LFO 2 opens it up, so LEVEL moves only through LFO 2.
    @Test func lfoModulatesAnotherLfosDepth() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        setLFO(h, 0, rate: 0.6, depth: 0, dest: SC_P_LEVEL)
        h.run(seconds: 0.3)
        #expect(sc_effective_param(h.engine, 0, SC_P_LEVEL) == sc_get_param(h.engine, 0, SC_P_LEVEL))
        setLFO(h, 1, rate: 0.5, depth: 1, dest: sc_mod_param(0, SC_MOD_DEPTH)) // 1 Hz
        var depths: [Float] = [], levels = Set<Float>()
        for _ in 0..<100 {
            h.run(seconds: 0.02)
            depths.append(sc_effective_param(h.engine, 0, sc_mod_param(0, SC_MOD_DEPTH)))
            levels.insert((sc_effective_param(h.engine, 0, SC_P_LEVEL) * 100).rounded())
        }
        #expect(depths.max()! > 0.5 && depths.min()! == 0)
        #expect(levels.count >= 5)
    }

    // Which slot drives which doesn't matter: LFO 1 -> LFO 2 matches LFO 2 -> LFO 1 exactly.
    @Test func lfoToLfoDoesNotDependOnSlotOrder() {
        func trace(driver: Int32, driven: Int32) -> [Float] {
            let h = Harness()
            h.recordSine(seconds: 0.5)
            setLFO(h, driven, rate: 0.6, depth: 0.5, dest: SC_P_PAN)
            setLFO(h, driver, rate: 0.35, depth: 0.7, dest: sc_mod_param(driven, SC_MOD_RATE))
            return (0..<80).map { _ in
                h.run(seconds: 0.01)
                return sc_effective_param(h.engine, 0, SC_P_PAN)
            }
        }
        let a = trace(driver: 0, driven: 1), b = trace(driver: 1, driven: 0)
        #expect(a == b)
        #expect(Set(a).count > 20)
    }

    // Two LFOs on each other's RATE and DEPTH (and one on its own rate) form a feedback loop: it
    // stays bounded and keeps moving instead of sticking or blowing up.
    @Test func lfosModulatingEachOtherStayBoundedAndAlive() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        setLFO(h, 0, rate: 0.5, depth: 0.8, dest: sc_mod_param(1, SC_MOD_RATE))
        setLFO(h, 1, rate: 0.4, depth: 0.8, dest: sc_mod_param(0, SC_MOD_RATE))
        setLFO(h, 2, rate: 0.55, depth: 0.6, dest: sc_mod_param(2, SC_MOD_RATE)) // itself
        setLFO(h, 3, rate: 0.3, depth: 1, dest: sc_mod_param(0, SC_MOD_DEPTH))
        var rates: [[Float]] = [[], [], []]
        for _ in 0..<500 {
            h.run(seconds: 0.02)
            let s = h.state()
            for v in [s.modValues.0, s.modValues.1, s.modValues.2, s.modValues.3] {
                #expect(v.isFinite && abs(v) <= 1)
            }
            for slot in 0..<3 {
                let r = sc_effective_param(h.engine, 0, sc_mod_param(Int32(slot), SC_MOD_RATE))
                #expect(r >= 0 && r <= 1)
                rates[slot].append(r)
            }
        }
        for r in rates { #expect(r.max()! - r.min()! > 0.2) }
    }
}

@Suite struct EffectTests {
    @Test func delayAndShimmerReverbProduceTails() {
        let h = Harness()
        h.set(SC_P_SEND_DELAY, 1)
        h.set(SC_P_SEND_REVERB, 1)
        h.set(SC_G_SHIMMER, 1)
        h.recordSine(seconds: 0.3)
        h.run(seconds: 0.5)
        h.command(SC_CMD_CLEAR)
        let tail = h.run(seconds: 0.5)
        #expect(rms(tail.l) > 0.005)
        #expect(tail.l.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
    }

    /// The delay's return alone (render with the send on minus the same render with it off), with the
    /// longest delay time so the reverse heads read the furthest back the buffer allows.
    private func delayWet(reverse: Float, toggleAt: Double? = nil) -> [Float] {
        func render(send: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.set(SC_G_DELAY_TIME, 2000)
            h.set(SC_G_DELAY_FEEDBACK, 0.5)
            h.set(SC_G_DELAY_REVERSE, reverse)
            h.set(SC_P_SEND_DELAY, send)
            h.recordSine(seconds: 0.7)
            var out = h.run(seconds: toggleAt ?? 6).l
            if let toggleAt {
                h.set(SC_G_DELAY_REVERSE, 1 - reverse)
                out += h.run(seconds: 6 - toggleAt).l
            }
            return out
        }
        let wet = render(send: 1), dry = render(send: 0)
        return zip(wet, dry).map { $0 - $1 }
    }

    /// Mute silences a track; while any track is soloed only soloed tracks are heard.
    @Test func muteAndSoloGateTrackOutput() {
        let h = Harness()
        for t: Int32 in 0..<2 {
            h.dryOnly(track: t)
            h.recordSine(seconds: 0.3, track: t)
        }
        func level(_ setup: () -> Void) -> Float {
            setup()
            _ = h.run(seconds: 0.05) // let the 5 ms fade settle
            return rms(h.run(seconds: 0.2).l)
        }
        func reset() { for t: Int32 in 0..<2 { h.set(SC_P_MUTE, 0, track: t); h.set(SC_P_SOLO, 0, track: t) } }
        let both = level(reset)
        let oneMuted = level { reset(); h.set(SC_P_MUTE, 1, track: 0) }
        let allMuted = level { h.set(SC_P_MUTE, 1, track: 1) }
        let soloed = level { reset(); h.set(SC_P_SOLO, 1, track: 1) }
        let soloedButMuted = level { h.set(SC_P_MUTE, 1, track: 1) }
        #expect(both > 0.05)
        #expect(oneMuted > 0.01 && oneMuted < 0.9 * both)
        #expect(allMuted < 1e-5)
        #expect(abs(soloed - oneMuted) < 0.01 * both) // solo T2 == mute T1 with two tracks
        #expect(soloedButMuted < 1e-5)
    }

    /// Width 0 keeps the repeats centred (left == right); width 1 ping-pongs, so the first repeat is left only.
    @Test func delayWidthCentresOrPingPongs() {
        func wet(width: Float) -> (l: [Float], r: [Float]) {
            func render(send: Float) -> (l: [Float], r: [Float]) {
                let h = Harness()
                h.dryOnly()
                h.set(SC_G_DELAY_TIME, 500)
                h.set(SC_G_DELAY_FEEDBACK, 0.5)
                h.set(SC_G_DELAY_WIDTH, width)
                h.recordSine(seconds: 0.2)
                h.set(SC_P_SEND_DELAY, send) // the delay hears the loop from here on
                return h.run(seconds: 3)
            }
            let a = render(send: 1), b = render(send: 0)
            return (zip(a.l, b.l).map { $0 - $1 }, zip(a.r, b.r).map { $0 - $1 })
        }
        let centred = wet(width: 0)
        #expect(rms(centred.l) > 0.01)
        #expect(zip(centred.l, centred.r).allSatisfy { abs($0 - $1) < 1e-4 })
        let wide = wet(width: 1)
        #expect(rms(wide.l) > 0.01 && rms(wide.r) > 0.01)
        // First repeat arrives at 0.5 s on the left; the right only hears it after a second pass (1 s).
        let first = 26_000..<46_000
        #expect(rms(wide.l[first]) > 0.01)
        #expect(rms(wide.r[first]) < 0.05 * rms(wide.l[first]))
    }

    @Test func reverseDelayProducesItsOwnBoundedTail() {
        let fwd = delayWet(reverse: 0), rev = delayWet(reverse: 1)
        #expect(rms(rev) > 0.01)
        #expect(rev.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        // Same energy ballpark, but not the same signal: correlation between the two returns is low.
        var dot = 0.0, ef = 0.0, er = 0.0
        for (a, b) in zip(fwd, rev) { dot += Double(a * b); ef += Double(a * a); er += Double(b * b) }
        #expect(abs(dot) / sqrt(ef * er) < 0.5)
        #expect(sqrt(er / ef) > 0.3 && sqrt(er / ef) < 3)
    }

    @Test func togglingReverseDoesNotClick() {
        // A 440 Hz sine at amplitude <= 1 moves at most ~0.06 per sample; a hard switch between taps reading
        // unrelated audio would jump far more.
        for start: Float in [0, 1] {
            let wet = delayWet(reverse: start, toggleAt: 3.3)
            let i0 = Int(3.3 * 48_000)
            let jump = (i0 - 256..<i0 + 4_800).map { abs(wet[$0] - wet[$0 - 1]) }.max() ?? 0
            #expect(jump < 0.1)
        }
    }

    @Test func randomParameterStormStaysBounded() {
        let h = Harness()
        for t: Int32 in 0..<4 { h.recordSine(seconds: 0.3 + Double(t) * 0.1, track: t) }
        var rng = SeededGenerator(seed: 0x5B00_1)
        for _ in 0..<100 {
            for t: Int32 in 0..<4 {
                for _ in 0..<6 {
                    let p = param(Int.random(in: 0..<Int(SC_PARAM_COUNT.rawValue), using: &rng))
                    let info = sc_param_info(p)
                    h.set(p, Float.random(in: info.minValue...info.maxValue, using: &rng), track: t)
                }
                if Int.random(in: 0..<20, using: &rng) == 0 { h.command(SC_CMD_RETRIGGER, track: t) }
            }
            let out = h.run(seconds: 0.05)
            #expect(out.l.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
            #expect(out.r.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        }
    }
}
