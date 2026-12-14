import Foundation
import SamplerCore
import Testing

/// The filter's comb type (SC_P_FILTER_TYPE = 1).
@Suite struct CombFilterTests {
    /// The FILTER value whose comb delay is `hz` (positive feedback; negate it for the hollow side).
    func filterValue(forHz hz: Double) -> Float {
        Float(log(hz / 30) / log(4000 / 30.0))
    }

    /// Deterministic white noise in -amp...amp.
    func noise(_ amp: Float) -> (Int) -> Float {
        { i in
            var x = UInt32(truncatingIfNeeded: i &* 747_796_405 &+ 2_891_336_453)
            x = ((x >> ((x >> 28) &+ 4)) ^ x) &* 277_803_737
            x = (x >> 22) ^ x
            return amp * (Float(x) / Float(UInt32.max) * 2 - 1)
        }
    }

    /// A track looping a second of noise through the comb, fully wet.
    func combHarness(filter: Float, resonance: Float) -> Harness {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: noise(0.3))
        h.command(SC_CMD_RECORD)
        h.set(SC_P_FILTER_TYPE, 1)
        h.set(SC_P_FILTER, filter)
        h.set(SC_P_RESONANCE, resonance)
        h.set(SC_P_FILTER_MIX, 1)
        h.run(seconds: 0.2)
        return h
    }

    /// Mean power within 3 Hz of `freq`.
    func meanPower(_ x: [Float], _ freq: Double, _ sr: Double) -> Double {
        let bins = stride(from: freq - 3, through: freq + 3, by: 0.5).map { power(x, $0, sr) }
        return bins.reduce(0, +) / Double(bins.count)
    }

    @Test func pitchMappingCoversTheRange() {
        #expect(abs(sc_comb_hz(0) - 30) < 0.01)
        #expect(abs(sc_comb_hz(1) - 4000) < 0.5)
        #expect(abs(sc_comb_hz(-1) - 2000) < 0.5) // negative feedback sounds an octave down
        #expect(abs(sc_comb_hz(filterValue(forHz: 200)) - 200) < 0.1)
    }

    @Test func typeIsAChoice() {
        #expect(sc_param_choice_label(SC_P_FILTER_TYPE, 0).map { String(cString: $0) } == "DJ")
        #expect(sc_param_choice_label(SC_P_FILTER_TYPE, 1).map { String(cString: $0) } == "Comb")
    }

    @Test func positiveFeedbackPeaksAtEveryHarmonic() {
        let h = combHarness(filter: filterValue(forHz: 200), resonance: 0.75)
        let out = h.run(seconds: 0.5).l
        let sr = h.sampleRate
        // Peaks at 200, 400; notches halfway between.
        #expect(meanPower(out, 200, sr) > 20 * meanPower(out, 300, sr))
        #expect(meanPower(out, 400, sr) > 20 * meanPower(out, 500, sr))
    }

    @Test func negativeFeedbackPeaksAtOddHarmonicsAnOctaveDown() {
        let h = combHarness(filter: -filterValue(forHz: 200), resonance: 0.75)
        let out = h.run(seconds: 0.5).l
        let sr = h.sampleRate
        // Peaks at 100, 300, 500; notches at 200, 400.
        #expect(meanPower(out, 100, sr) > 20 * meanPower(out, 200, sr))
        #expect(meanPower(out, 300, sr) > 20 * meanPower(out, 400, sr))
    }

    @Test func fullResonanceStaysBounded() {
        for f: Float in [-1, -0.5, 0, 0.3, 1] {
            let h = combHarness(filter: f, resonance: 1)
            let out = h.run(seconds: 1.0).l
            #expect(out.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
            #expect(rms(out) > 0.01)
        }
    }

    @Test func mixZeroIsDry() {
        func render(_ type: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 0.5)
            h.set(SC_P_FILTER_TYPE, type)
            h.set(SC_P_RESONANCE, 0.9)
            h.run(seconds: 0.1)
            return h.run(seconds: 0.3).l
        }
        #expect(zip(render(0), render(1)).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func modulatedPitchSweepsWithoutClicks() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_FILTER_TYPE, 1)
        h.set(SC_P_RESONANCE, 0.8)
        h.set(SC_P_FILTER_MIX, 1)
        h.set(SC_P_FILTER, 0.5)
        h.run(seconds: 0.2)
        var out: [Float] = []
        for step in 0..<100 { // sweep through centre, where the feedback flips sign
            h.set(SC_P_FILTER, 0.5 - Float(step) / 100)
            out += h.run(seconds: 0.005).l
        }
        let jump = zip(out.dropFirst(), out).map { abs($0 - $1) }.max()!
        #expect(jump < 0.3)
    }

    @Test func typeChangeDucksWithoutClicks() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_FILTER, 0.4)
        h.set(SC_P_FILTER_MIX, 1)
        let before = h.run(seconds: 0.2).l
        h.set(SC_P_FILTER_TYPE, 1)
        let during = h.run(seconds: 0.2).l
        let steady = zip(before.dropFirst(), before).map { abs($0 - $1) }.max()!
        let after = during[4_800...]
        let steadyAfter = zip(after.dropFirst(), after).map { abs($0 - $1) }.max()!
        let swap = during[..<4_800]
        let jump = zip(swap.dropFirst(), swap).map { abs($0 - $1) }.max()!
        #expect(jump < 2 * max(steady, steadyAfter))
        let blocks = stride(from: 0, to: 4_800, by: 48).map { rms(during[$0..<$0 + 48]) }
        #expect(blocks.min()! < 0.05 * rms(before))
        #expect(rms(after) > 0.05)
    }
}

/// KEY (SC_P_FILTER_KEY): the comb's pitch snapped to semitones.
@Suite struct CombKeySnapTests {
    func semitonesFromA440(_ hz: Float) -> Float { 12 * log2(hz / 440) }

    @Test func snapLandsOnSemitonesOnBothSides() {
        for f in stride(from: Float(-1), through: 1, by: 0.013) {
            let s = sc_comb_snap(f)
            let semis = semitonesFromA440(sc_comb_hz(s))
            #expect(abs(semis - semis.rounded()) < 0.01, "f \(f)")
            #expect((s < 0) == (f < 0), "f \(f) changed side")
            #expect(abs(s) <= 1)
            // The nearest semitone: within half a semitone of the unsnapped pitch.
            #expect(abs(semis - semitonesFromA440(sc_comb_hz(f))) <= 0.5 + 1e-3, "f \(f)")
        }
    }

    @Test func snapIsIdempotentAndKnowsA() {
        let a = sc_comb_snap(Float(log(220.0 / 30) / log(4000 / 30.0)) + 0.002)
        #expect(abs(sc_comb_hz(a) - 220) < 0.05)
        #expect(abs(sc_comb_snap(a) - a) < 1e-5)
    }

    @Test func keyIsASwitch() {
        #expect(sc_param_choice_label(SC_P_FILTER_KEY, 1).map { String(cString: $0) } == "On")
    }

    @Test func keySnapsTheSoundingPitch() {
        // FILTER at 216 Hz, nearest note A3 (220 Hz): with KEY on the peaks sit on A3's harmonics, without it on
        // 216 Hz's. Found at the 4th harmonic, where they're 16 Hz apart.
        func fourthHarmonicPeak(key: Float) -> Double {
            let t = CombFilterTests()
            let h = t.combHarness(filter: t.filterValue(forHz: 216), resonance: 0.9)
            h.set(SC_P_FILTER_KEY, key)
            h.run(seconds: 0.2)
            let out = h.run(seconds: 0.5).l
            return stride(from: 850.0, through: 900, by: 0.5).max {
                power(out, $0, h.sampleRate) < power(out, $1, h.sampleRate)
            }!
        }
        #expect(abs(fourthHarmonicPeak(key: 1) - 880) <= 2)
        #expect(abs(fourthHarmonicPeak(key: 0) - 864) <= 2)
    }
}
