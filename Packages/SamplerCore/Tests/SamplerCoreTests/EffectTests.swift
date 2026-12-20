import Foundation
import SamplerCore
import Testing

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

    /// The reverb's return alone, after the sound that fed it has gone: recorded noise sent to it, then cleared.
    private func reverbTail(decay: Float = 3.5, damp: Float = 0.4, level: Float = 0.8, size: Float = 1,
                            shimmer: Float = 0, shimmerTone: Float = 0.45, interval: SCShimmerInterval = SC_SHIMMER_OCTAVE,
                            seconds: Double = 1.5) -> [Float] {
        let h = Harness()
        h.set(SC_G_REVERB_SIZE, size)
        h.set(SC_P_SEND_DELAY, 0)
        h.set(SC_P_SEND_REVERB, 1)
        h.set(SC_G_SHIMMER, shimmer)
        h.set(SC_G_SHIMMER_TONE, shimmerTone)
        h.set(SC_G_SHIMMER_INTERVAL, Float(interval.rawValue))
        h.set(SC_G_REVERB_DECAY, decay)
        h.set(SC_G_REVERB_DAMP, damp)
        h.set(SC_G_REVERB_LEVEL, level)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.3, input: noise(0.3))
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_CLEAR)
        return h.run(seconds: seconds).l
    }

    @Test func reverbDecaySetsHowLongTheTailLasts() {
        // A second after the sound stops: a long DECAY still rings, a short one has died away.
        let long = rms(reverbTail(decay: 8).suffix(24_000)), short = rms(reverbTail(decay: 0.5).suffix(24_000))
        #expect(long > 0.002)
        #expect(long > 20 * short)
    }

    @Test func fullShimmerStandsOutInTheTail() {
        let plain = rms(reverbTail().suffix(24_000)), shimmer = rms(reverbTail(shimmer: 1).suffix(24_000))
        #expect(shimmer > 1.5 * plain) // about +4.5 dB here (the old octave shifter added under 1 dB)
    }

    @Test func shimmerToneSetsItsBrightness() {
        let dark = brightness(reverbTail(shimmer: 1, shimmerTone: 0).suffix(24_000))
        let open = brightness(reverbTail(shimmer: 1, shimmerTone: 1).suffix(24_000))
        #expect(open > 1.5 * dark)
    }

    @Test(arguments: [SC_SHIMMER_OCTAVE, SC_SHIMMER_OCT_FIFTH, SC_SHIMMER_UP_DOWN, SC_SHIMMER_FIFTH])
    func fullShimmerStillDiesAway(interval: SCShimmerInterval) {
        // Fed back at full, every interval still fades with the tail instead of droning on (or blowing up).
        let t = reverbTail(decay: 2, shimmer: 1, interval: interval, seconds: 4)
        #expect(t.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        #expect(rms(t[144_000..<192_000]) < 0.1 * rms(t[12_000..<60_000]))
    }

    @Test func reverbDampDarkensTheTail() {
        // From a quarter second after the clear (before that the cut itself dominates), the late tail.
        let open = brightness(reverbTail(damp: 0)[12_000..<36_000]), damped = brightness(reverbTail(damp: 1)[12_000..<36_000])
        #expect(damped < 0.3 * open)
    }

    /// Frames from a 5 ms burst in the loop to the reverb's first echo of it.
    private func reverbArrival(size: Float) -> Int {
        let h = Harness()
        h.set(SC_P_SEND_DELAY, 0)
        h.set(SC_P_SEND_REVERB, 1)
        h.set(SC_G_SHIMMER, 0)
        h.set(SC_G_REVERB_DECAY, 0.4)
        h.set(SC_G_REVERB_SIZE, size)
        let start = h.frame, burst = noise(0.5)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1, input: { i in (14_400..<14_640).contains(i - start) ? burst(i) : 0 })
        h.command(SC_CMD_RECORD)
        let out = h.run(seconds: 2).l
        // The last pass: by then the first pass's tail is long gone.
        guard let b = out[48_000...].firstIndex(where: { abs($0) > 0.05 }),
              let echo = out[(b + 300)...].firstIndex(where: { abs($0) > 1e-3 }) else { return -1 }
        return echo - b
    }

    @Test func reverbSizeSpacesTheReflections() {
        let small = reverbArrival(size: 0.25), unit = reverbArrival(size: 1), large = reverbArrival(size: 2)
        #expect(small > 0 && unit > 0 && large > 0)
        #expect(large > Int(1.5 * Double(unit)))
        #expect(small < Int(0.6 * Double(unit)))
    }

    @Test func reverbDecayHoldsAtAnySize() {
        // DECAY is a time: the tail falls by the same dB over the same second whatever the room's size.
        func fall(_ size: Float) -> Float {
            let t = reverbTail(decay: 2, size: size, seconds: 1.5)
            return db(rms(t[48_000..<72_000]) / rms(t[12_000..<36_000]))
        }
        let small = fall(0.5), large = fall(2)
        #expect(small < -6 && large < -6)
        #expect(abs(small - large) < 4)
    }

    @Test func reverbScopeIsTheReturnAlone() {
        // After the sound is cleared, the master output is the reverb's return: the scope holds the same samples.
        func scope(level: Float) -> (scope: [Float], out: [Float]) {
            let h = Harness()
            h.set(SC_P_SEND_DELAY, 0)
            h.set(SC_P_SEND_REVERB, 1)
            h.set(SC_G_REVERB_LEVEL, level)
            h.command(SC_CMD_RECORD)
            h.run(seconds: 0.3, input: noise(0.3))
            h.command(SC_CMD_RECORD)
            h.run(seconds: 0.5)
            h.command(SC_CMD_CLEAR)
            let out = h.run(seconds: 0.3)
            var buf = [Float](repeating: 0, count: Int(SC_SCOPE_SAMPLES))
            #expect(sc_reverb_scope(h.engine, &buf, Int32(buf.count)) == SC_SCOPE_SAMPLES)
            return (buf, zip(out.l.suffix(buf.count), out.r.suffix(buf.count)).map { ($0 + $1) / 2 })
        }
        let on = scope(level: 0.8)
        #expect(rms(on.scope) > 0.002)
        // The master volume scales the output, so compare shapes: the same signal, sample for sample.
        let dot = zip(on.scope, on.out).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        let corr = dot / (rms(on.scope) * rms(on.out) * Float(on.scope.count))
        #expect(corr > 0.98)
        #expect(rms(scope(level: 0).scope) < 1e-6)
    }

    @Test func reverbReturnScalesTheTail() {
        let full = rms(reverbTail(level: 1, seconds: 0.5)), half = rms(reverbTail(level: 0.5, seconds: 0.5))
        #expect(full > 0.002)
        // (After the first ms: the distortion insert delays the dry signal by Distortion::kLatency samples.)
        #expect(rms(reverbTail(level: 0, seconds: 0.5).dropFirst(48)) < 1e-6)
        #expect(full > 1.5 * half && full < 6 * half) // a curved knob: louder, not necessarily twice
    }

    /// The delay's return after the sound has stopped: recorded noise sent to it at 250 ms, then cleared.
    private func delayRepeats(tone: Float, feedback: Float) -> [Float] {
        let h = Harness()
        h.set(SC_P_SEND_REVERB, 0)
        h.set(SC_P_SEND_DELAY, 1)
        h.set(SC_G_DELAY_TIME, 250)
        h.set(SC_G_DELAY_FEEDBACK, feedback)
        h.set(SC_G_DELAY_TONE, tone)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.2, input: noise(0.3))
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.4)
        h.command(SC_CMD_CLEAR)
        return h.run(seconds: 1.5).l
    }

    /// TONE filters what is heard, so even a single repeat (no feedback) is darker; and the later repeats too.
    @Test func delayToneDarkensEveryRepeat() {
        let firstBright = delayRepeats(tone: 1, feedback: 0), firstDark = delayRepeats(tone: 0, feedback: 0)
        #expect(rms(firstDark) > 0.001)
        #expect(brightness(firstDark) < 0.5 * brightness(firstBright))
        let laterBright = delayRepeats(tone: 1, feedback: 0.8)[36_000...]
        let laterDark = delayRepeats(tone: 0, feedback: 0.8)[36_000...] // the third repeat on
        #expect(rms(laterDark) > 0.0005)
        #expect(brightness(laterDark) < 0.5 * brightness(laterBright))
    }

    /// Each repeat is filtered once more than the one before it: later repeats are darker than the first.
    @Test func delayRepeatsDarkenOneAfterAnother() {
        let out = delayRepeats(tone: 0.5, feedback: 0.7)
        // The clear lands mid-loop; repeats keep arriving every 250 ms. Compare an early window with a late one.
        let early = brightness(out[0..<12_000]), late = brightness(out[48_000..<72_000])
        #expect(late < 0.7 * early)
    }

    /// The master's soft limiter: untouched below its knee (0.8), held under full scale above it.
    @Test func masterLimiterIsCleanBelowItsKneeAndHoldsLoudSignals() {
        func monitorPeak(_ amp: Float) -> Float {
            let h = Harness()
            h.set(SC_G_MONITOR, 1)
            h.set(SC_G_MASTER, 1)
            let out = h.run(seconds: 0.3, input: h.sine(440, amp))
            return out.l.suffix(4_800).map(abs).max()!
        }
        let quiet = monitorPeak(0.2), quieter = monitorPeak(0.1)
        #expect(abs(quiet - 0.2) < 0.01) // monitor and master at full: passed as it is
        #expect(abs(quiet / quieter - 2) < 0.02) // linear below the knee
        let loud = monitorPeak(4)
        #expect(loud <= 1 && loud > 0.95) // squashed under full scale, not cut down to the knee
    }
}
