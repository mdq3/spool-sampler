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
}
