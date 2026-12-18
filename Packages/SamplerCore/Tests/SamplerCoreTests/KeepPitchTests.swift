import Foundation
import SamplerCore
import Testing

/// SC_P_KEEP_PITCH: SPEED changes the tape's timing, not its pitch. In Loop mode the tape is time-stretched (read ahead
/// of the head by the stretcher's latency, so it still plays in step with the head); in Grain mode the grains keep
/// their PITCH; in Chop mode slices play at their own pitch, cut short by the next or stopping at their own end.
@Suite struct KeepPitchTests {
    let sr = 48_000.0

    /// A stopped track holding `seconds` of tape made by `wave` (frame → sample).
    private func tape(_ h: Harness, seconds: Double, track: Int32 = 0, _ wave: (Int) -> Float) {
        let n = Int(seconds * sr)
        let x = (0..<n).map(wave)
        #expect(sc_paste_sample(h.engine, track, x, x, Int32(n)) == 1)
        h.run(seconds: 0.01)
        h.dryOnly(track: track)
        h.set(SC_P_BRAKE, 0, track: track) // starts and stops at once, unless a test says otherwise
    }

    private func sine(_ freq: Double, _ amp: Float = 0.5) -> (Int) -> Float {
        { [sr] i in amp * Float(sin(2 * .pi * freq * Double(i) / sr)) }
    }

    /// RMS of `x` in `window`-frame windows.
    private func envelope(_ x: [Float], window: Int = 240) -> [Float] {
        stride(from: 0, to: x.count - window, by: window).map { rms(x[$0..<$0 + window]) }
    }

    @Test func theLookaheadIsAboutATenthOfASecond() {
        let h = Harness()
        let frames = Int(sc_keep_pitch_lookahead(h.engine))
        #expect(frames > 2400 && frames < 9600)
    }

    @Test(arguments: [1.5, 0.75, -1.25] as [Float])
    func loopKeepsItsPitchAtAnySpeed(speed: Float) {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.set(SC_P_SPEED, speed)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        let out = Array(h.run(seconds: 1.2).l[9600...])
        let shifted = 440 * Double(abs(speed))
        #expect(bandPower(out, 440, sr) > 50 * bandPower(out, shifted, sr), "speed \(speed)")
    }

    @Test func withoutItTheSpeedBendsThePitch() {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.set(SC_P_SPEED, 1.5)
        h.command(SC_CMD_PLAY)
        let out = Array(h.run(seconds: 1).l[9600...])
        #expect(bandPower(out, 660, sr) > 50 * bandPower(out, 440, sr))
    }

    @Test func theTimingIsTheSpeedsAndTheSoundIsInStepWithTheHead() throws {
        // Tone for the first half of the tape, silence after: at 1.25x the tone ends 0.4 s after PLAY, by the head.
        let h = Harness()
        tape(h, seconds: 1) { [sr] i in Double(i) < sr / 2 ? 0.5 * Float(sin(2 * .pi * 440 * Double(i) / sr)) : 0 }
        h.set(SC_P_SPEED, 1.25)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        let env = envelope(h.run(seconds: 0.6).l)
        #expect(env[1] > 0.1) // sounding after the usual 5 ms fade-in: the start isn't held back by the stretcher
        let end = try #require(env.firstIndex { $0 < 0.05 }) // windows of 5 ms
        #expect(abs(Double(end) * 0.005 - 0.4) < 0.015, "the tone ended at \(Double(end) * 0.005) s")
        #expect(abs(Double(sc_track_state(h.engine, 0).playhead) - 0.75) < 0.01) // 0.6 s x 1.25 of a 1 s tape
    }

    @Test func aRetriggerLandsAtOnce() {
        let h = Harness()
        tape(h, seconds: 1) { [sr] i in Double(i) < sr / 10 ? 0.5 * Float(sin(2 * .pi * 440 * Double(i) / sr)) : 0 }
        h.set(SC_P_SPEED, 0.8)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.5) // in the silent part
        h.command(SC_CMD_RETRIGGER)
        let env = envelope(h.run(seconds: 0.2).l)
        #expect(env[1] > 0.1) // the tone at the loop start is back within 10 ms, not after the lookahead
        #expect(env[30] < 0.05) // and gone 0.125 s of tape (0.156 s) later
    }

    @Test func theBrakeStillWindsItDown() {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.set(SC_P_SPEED, 1.5)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.5)
        h.set(SC_P_BRAKE, 0.5)
        h.command(SC_CMD_PLAY) // pause: the tape brakes for half a second
        let out = h.run(seconds: 0.8).l
        let env = envelope(out)
        #expect(env.prefix(20).allSatisfy { $0 > 0.1 }) // still sounding as it starts to slow (not cut by the restart)
        #expect(env[env.count - 1] < 0.01) // stopped
        // Halfway down it plays about half as high as it did: the brake bends the pitch, as on tape.
        let mid = Array(out[Int(0.22 * sr)..<Int(0.28 * sr)])
        #expect(bandPower(mid, 220, sr, width: 40) > bandPower(mid, 440, sr, width: 10))
    }

    /// Pitch (cents from 440 Hz) by zero crossings, in 40 ms windows.
    private func pitchCents(_ x: [Float]) -> [Double] {
        let w = Int(0.04 * sr)
        return stride(from: 0, to: x.count - w, by: w / 2).compactMap { s in
            var ups: [Double] = []
            for i in s + 1..<s + w where x[i - 1] < 0 && x[i] >= 0 {
                ups.append(Double(i - 1) + Double(-x[i - 1] / (x[i] - x[i - 1])))
            }
            guard ups.count > 3 else { return nil }
            return 1200 * log2(Double(ups.count - 1) * sr / (ups.last! - ups.first!) / 440)
        }
    }

    @Test func anLfoOnSpeedMovesTheTimingNotThePitch() {
        let h = Harness()
        tape(h, seconds: 4, sine(440))
        h.set(SC_P_SPEED, 1.5)
        h.set(SC_P_KEEP_PITCH, 1)
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SINE)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.3) // 0.3 Hz
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.08)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_SPEED))
        h.set(sc_mod_param(0, SC_MOD_ON), 1)
        h.command(SC_CMD_PLAY)
        var lo: Float = 9, hi: Float = -9, out: [Float] = []
        for _ in 0..<200 {
            out += h.run(seconds: 0.01).l
            let s = sc_effective_param(h.engine, 0, SC_P_SPEED)
            lo = min(lo, s)
            hi = max(hi, s)
        }
        #expect(hi - lo > 0.5) // the LFO really swings the speed (about 1.2x to 2x)
        let cents = pitchCents(Array(out[Int(0.3 * sr)...]))
        #expect(cents.allSatisfy { abs($0) < 50 }, "pitch \(cents.min()!)…\(cents.max()!) cents")
    }

    /// Largest frame-to-frame step (a 440 Hz sine at 0.5 through the default level moves about 0.015 at most).
    private func worstStep(_ x: [Float]) -> Float {
        (1..<x.count).reduce(0) { max($0, abs(x[$1] - x[$1 - 1])) }
    }

    @Test(arguments: [false, true]) func aPartWindowWrapsAndBouncesCleanly(bounce: Bool) {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.set(SC_P_START, 0.2)
        h.set(SC_P_END, 0.3) // 0.2 s window: several wraps / turns a second at 1.4x
        h.set(SC_P_BOUNCE, bounce ? 1 : 0)
        h.set(SC_P_SPEED, 1.4)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        let out = Array(h.run(seconds: 1.5).l[Int(0.2 * sr)...])
        #expect(bandPower(out, 440, sr) > 30 * bandPower(out, 616, sr))
        #expect(worstStep(out) < 0.06, "worst step \(worstStep(out))")
    }

    @Test(arguments: [1.5, 0.75, -1.25] as [Float])
    func chopSlicesKeepTheirPitch(speed: Float) {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_SPEED, speed)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        let out = Array(h.run(seconds: 1.2).l[9600...])
        #expect(bandPower(out, 440, sr) > 50 * bandPower(out, 440 * Double(abs(speed)), sr), "speed \(speed)")
    }

    /// Four slices of a 1 s tape, each a tone that runs to its slice's end; the second slice is at 880 Hz.
    private func sliceTape(_ h: Harness) {
        tape(h, seconds: 1) { [sr] i in
            let t = Double(i) / sr
            return 0.5 * Float(sin(2 * .pi * (t >= 0.25 && t < 0.5 ? 880 : 440) * t))
        }
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_SLICES, 4)
        h.set(SC_P_KEEP_PITCH, 1)
    }

    @Test func slowerSlicesStopAtTheirEndLeavingAGap() {
        let h = Harness()
        sliceTape(h)
        h.set(SC_P_SPEED, 0.5) // a slice every 0.5 s; each plays its 0.25 s at its own pitch
        h.command(SC_CMD_PLAY)
        let out = h.run(seconds: 1).l
        let env = envelope(out) // 5 ms windows
        #expect(env[10..<48].allSatisfy { $0 > 0.1 }) // the first slice sounds…
        #expect(env[52..<98].allSatisfy { $0 < 0.005 }) // …stops at its end (no 880 Hz from the next slice leaking in)
        #expect(env[102..<148].allSatisfy { $0 > 0.1 }) // the second slice on its trigger, at 0.5 s
        let second = Array(out[Int(0.52 * sr)..<Int(0.74 * sr)])
        #expect(bandPower(second, 880, sr) > 50 * bandPower(second, 440, sr))
    }

    @Test func fasterSlicesAreCutByTheNext() {
        let h = Harness()
        sliceTape(h)
        h.set(SC_P_SPEED, 2) // a slice every 0.125 s: each plays only its first half
        h.command(SC_CMD_PLAY)
        let out = h.run(seconds: 0.5).l
        #expect(envelope(out)[2..<98].allSatisfy { $0 > 0.1 }) // no gaps
        let second = Array(out[Int(0.13 * sr)..<Int(0.245 * sr)]) // the second slice: 880 Hz at its own pitch
        #expect(bandPower(second, 880, sr) > 50 * bandPower(second, 1760, sr))
        #expect(bandPower(second, 880, sr) > 50 * bandPower(second, 440, sr))
    }

    /// Overdubs a 0.2 s burst of 440 Hz onto a silent 2 s tape playing at `speed` (a pass every 2/|speed| s) as soon
    /// as the overdub starts, and returns what plays from the end of the overdub on, and when the burst started.
    private func overdubBurst(_ h: Harness, speed: Float, keepPitch: Bool, mode: SCPlayMode = SC_MODE_LOOP)
        -> (out: [Float], burstAt: Double) {
        tape(h, seconds: 2) { _ in 0 }
        h.setMode(mode)
        h.set(SC_P_SPEED, speed)
        h.set(SC_P_KEEP_PITCH, keepPitch ? 1 : 0)
        h.set(SC_P_DUB_FEEDBACK, 1)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.2)
        h.command(SC_CMD_RECORD) // overdub
        let from = h.frame, burst = Int(0.2 * sr) // run's input is indexed by the harness's frame count
        h.run(seconds: 0.4) { [sr] i in
            i - from < burst ? 0.5 * Float(sin(2 * .pi * 440 * Double(i - from) / sr)) : 0
        }
        h.command(SC_CMD_RECORD)
        let out = h.run(seconds: 2 / Double(abs(speed)) + 0.2).l
        return (out, 2 / Double(abs(speed)) - 0.4) // a pass after it started, from 0.4 s after that
    }

    @Test(arguments: [1.5, 0.75] as [Float])
    func overdubsPlayBackInTheirOwnKeyWhereTheyWerePlayed(speed: Float) {
        let h = Harness()
        let (out, at) = overdubBurst(h, speed: speed, keepPitch: true)
        let env = envelope(out) // 5 ms windows
        let start = Int(at / 0.005)
        #expect(env[..<(start - 2)].allSatisfy { $0 < 0.01 }) // nothing before it
        #expect(env[(start + 3)..<(start + 38)].allSatisfy { $0 > 0.1 }, "the burst comes back in time, whole")
        #expect(env[(start + 48)...].allSatisfy { $0 < 0.01 }) // and ends when it ended (a few ms of smear)
        let burst = Array(out[Int((at + 0.03) * sr)..<Int((at + 0.17) * sr)])
        #expect(bandPower(burst, 440, sr) > 50 * bandPower(burst, 440 / Double(speed), sr))
    }

    @Test func overdubsAllowForTheInputsRoundTrip() {
        // Input arriving 20 ms after it was played (the device's round trip) lands 20 ms earlier on the tape.
        let h = Harness()
        sc_set_io_latency(h.engine, 960)
        let (out, at) = overdubBurst(h, speed: 1.5, keepPitch: true)
        let env = envelope(out)
        let onset = env.firstIndex { $0 > 0.05 }!
        #expect(abs(Double(onset) * 0.005 - (at - 0.02)) < 0.008, "came back at \(Double(onset) * 0.005) s")
    }

    @Test func withoutItAnOverdubPlaysAtThePitchItWasPlayed() {
        // The plain tape: written and played at the same speed, it's at the pitch it was played at, as before.
        let h = Harness()
        let (out, at) = overdubBurst(h, speed: 1.5, keepPitch: false)
        let burst = Array(out[Int((at + 0.03) * sr)..<Int((at + 0.17) * sr)])
        #expect(bandPower(burst, 440, sr) > 50 * bandPower(burst, 293.3, sr))
    }

    @Test(arguments: [SC_MODE_CHOP, SC_MODE_GRAIN]) func overdubsKeepTheirKeyInEveryMode(mode: SCPlayMode) {
        let h = Harness()
        if mode == SC_MODE_GRAIN {
            h.set(SC_P_GRAIN_SPRAY, 0)
            h.set(SC_P_GRAIN_POS, 0.23) // the burst: written from about 0.16 to 0.31 of the window
        }
        let (out, _) = overdubBurst(h, speed: 1.5, keepPitch: true, mode: mode)
        #expect(bandPower(out, 440, sr) > 50 * bandPower(out, 293.3, sr))
    }

    @Test func grainsKeepTheirPitch() {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_SPEED, 2)
        h.set(SC_P_KEEP_PITCH, 1)
        h.command(SC_CMD_PLAY)
        let out = Array(h.run(seconds: 1).l[9600...])
        #expect(bandPower(out, 440, sr) > 20 * bandPower(out, 880, sr))
        h.set(SC_P_KEEP_PITCH, 0)
        let bent = Array(h.run(seconds: 1).l[9600...])
        #expect(bandPower(bent, 880, sr) > 20 * bandPower(bent, 440, sr))
    }

    @Test func switchingItOnAndOffIsSmooth() {
        let h = Harness()
        tape(h, seconds: 2, sine(440))
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.3)
        var worst: Float = 0
        for on: Float in [1, 0, 1, 0] {
            h.set(SC_P_KEEP_PITCH, on)
            let out = h.run(seconds: 0.2).l
            for i in 1..<out.count { worst = max(worst, abs(out[i] - out[i - 1])) }
        }
        // A 440 Hz sine at 0.5 moves at most 0.029 a frame; a cut would jump far more.
        #expect(worst < 0.08)
    }

    /// Four looping tracks with KEEP PITCH, all overdubbing, all retriggered together over and over (each restart primes
    /// a stretcher at once, two per buffer at most): the worst 5 ms buffer must leave plenty of room.
    @Test func restartsOnEveryTrackFitInABuffer() {
        let h = Harness(maxSeconds: 10)
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) {
            tape(h, seconds: 4, track: t, sine(220 + 55 * Double(t)))
            h.set(SC_P_SPEED, 1.3, track: t)
            h.set(SC_P_KEEP_PITCH, 1, track: t)
            h.set(SC_P_HEAD2, 1, track: t)
            h.set(SC_P_WOW, 0.5, track: t)
            h.command(SC_CMD_PLAY, track: t)
        }
        h.run(seconds: 0.5)
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) { h.command(SC_CMD_RECORD, track: t) } // overdubbing, pitched to the tape
        h.run(seconds: 0.1)
        #expect((0..<Int32(SC_NUM_TRACKS)).allSatisfy { h.state($0).status == SC_TRACK_OVERDUBBING })
        var worst = 0.0, worstPlain = 0.0, total = 0.0
        let buffer = 240 // 5 ms
        for k in 0..<400 {
            let restart = k % 20 == 0
            if restart { for t: Int32 in 0..<Int32(SC_NUM_TRACKS) { h.command(SC_CMD_RETRIGGER, track: t) } }
            let start = DispatchTime.now().uptimeNanoseconds
            h.run(seconds: Double(buffer) / sr, chunk: buffer, input: sine(330)) // something to overdub
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            if restart { worst = max(worst, ms) } else { worstPlain = max(worstPlain, ms) }
            total += ms
        }
        print(String(format: "keep pitch x4: average %.3f ms, worst %.3f ms with four restarts, %.3f ms without",
                     total / 400, worst, worstPlain))
        #if !DEBUG // a debug build is many times slower (swift test -c release --filter KeepPitch)
        #expect(max(worst, worstPlain) < 2.5, "a buffer took \(max(worst, worstPlain)) ms of 5")
        #endif
    }
}
