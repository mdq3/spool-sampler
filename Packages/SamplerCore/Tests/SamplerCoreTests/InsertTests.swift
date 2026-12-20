import Foundation
import SamplerCore
import Testing

/// The insert effects one by one, MIX and ON, and the chain's order.
@Suite struct InsertTests {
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
        #expect(first == [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP,
                          SC_FX_DIST].map { Int32($0.rawValue) })
        // The default chain puts the distortion before the filter.
        var standard = [Int32](repeating: -1, count: Int(SC_NUM_INSERTS))
        sc_fx_order_decode(Int32(sc_param_info(SC_P_FX_ORDER).defaultValue), &standard)
        #expect(standard == [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_DIST, SC_FX_FILTER,
                             SC_FX_COMP].map { Int32($0.rawValue) })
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

    /// The DJ filter's level on a recorded tone, at a FILTER and RESO, wet only.
    private func djFilterLevel(tone: Double, filter: Float, reso: Float = 0, amp: Float = 0.3) -> Float {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: h.sine(tone, amp))
        h.command(SC_CMD_RECORD)
        h.set(SC_P_FILTER, filter)
        h.set(SC_P_RESONANCE, reso)
        h.set(SC_P_FILTER_MIX, 1)
        _ = h.run(seconds: 0.1)
        return rms(h.run(seconds: 0.3).l)
    }

    @Test func djFilterAboveCentreIsAHighPass() {
        // +0.8: cutting below about 3 kHz.
        #expect(djFilterLevel(tone: 440, filter: 0.8) < 0.05 * djFilterLevel(tone: 440, filter: 0))
        // +0.5 (about 450 Hz) keeps a high tone.
        #expect(djFilterLevel(tone: 6000, filter: 0.5) > 0.85 * djFilterLevel(tone: 6000, filter: 0))
        // And centre lets everything through on both sides.
        #expect(djFilterLevel(tone: 100, filter: 0) > 0.85 * djFilterLevel(tone: 100, filter: 0, amp: 0.3))
    }

    @Test func resonanceBoostsTheCutoff() {
        // FILTER placed so the cutoff sits on the tone, on both sides (LP 20 kHz·2^(9.5f), HP 20 Hz·2^(9f)).
        let hp = Float(log2(440.0 / 20) / 9), lp = Float(log2(440.0 / 20_000) / 9.5)
        for f in [hp, lp] {
            let flat = djFilterLevel(tone: 440, filter: f, reso: 0, amp: 0.03)
            let peaked = djFilterLevel(tone: 440, filter: f, reso: 1, amp: 0.03)
            #expect(peaked > 8 * flat)
        }
    }
}
