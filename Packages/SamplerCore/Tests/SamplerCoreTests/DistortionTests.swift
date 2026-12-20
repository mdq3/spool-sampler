import Foundation
import SamplerCore
import Testing

/// The distortion insert (SC_FX_DIST): its shapers' harmonics, BIAS, the DC blocker, MIX, its antialiasing and a type
/// change while it plays.
@Suite struct DistortionTests {
    /// A track playing a loop of a sine (a whole number of cycles, so the loop is seamless) through the distortion.
    private func harness(freq: Double = 440, amp: Float = 0.5, _ setup: (Harness) -> Void) -> Harness {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5, input: h.sine(freq, amp))
        h.command(SC_CMD_RECORD)
        setup(h)
        h.run(seconds: 0.1)
        return h
    }

    private func render(freq: Double = 440, amp: Float = 0.5, _ setup: (Harness) -> Void) -> [Float] {
        let h = harness(freq: freq, amp: amp, setup)
        return Array(h.run(seconds: 0.5).l.suffix(19_200))
    }

    private func distort(_ type: SCDistType, drive: Float, bias: Float = 0, mix: Float = 1) -> (Harness) -> Void {
        { h in
            h.set(SC_P_DIST_TYPE, type)
            h.set(SC_P_DIST_DRIVE, drive)
            h.set(SC_P_DIST_BIAS, bias)
            h.set(SC_P_DIST_MIX, mix)
        }
    }

    private func ratio(_ x: [Float], _ harmonic: Double, of freq: Double = 440) -> Double {
        power(x, freq * harmonic, 48_000) / power(x, freq, 48_000)
    }

    @Test func mixZeroIsDry() {
        let plain = render { _ in }
        let off = render(distort(SC_DIST_TRI_FOLD, drive: 1, bias: 0.5, mix: 0))
        #expect(zip(plain, off).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test func everyTypeAddsHarmonicsAndStaysBounded() {
        let clean = render { _ in }
        #expect(ratio(clean, 3) < 1e-4)
        for type in [SC_DIST_SOFT, SC_DIST_HARD, SC_DIST_FOLD, SC_DIST_TRI_FOLD] {
            let out = render(distort(type, drive: 0.8))
            #expect(out.allSatisfy { abs($0) <= 1.5 }, "\(type)")
            #expect(ratio(out, 3) > 0.01, "\(type)")
            // Symmetric shapers with no bias: odd harmonics only.
            #expect(ratio(out, 2) < 1e-4, "\(type)")
        }
    }

    /// SOFT is the former mixer DRIVE: tanh(g·x) / tanh(g), g = 1 + 24·DRIVE².
    @Test func softMatchesTheFormerDrive() {
        let drive: Float = 0.5
        let g = 1 + 24 * drive * drive
        let out = render(distort(SC_DIST_SOFT, drive: drive))
        let h = harness { _ in }
        let dry = Array(h.run(seconds: 0.5).l.suffix(19_200))
        // The output is after the track's level and pan: k, from the loop's recorded 0.5 amplitude.
        let k = dry.map(abs).max()! / 0.5
        let expected = dry.map { k * tanh(g * $0 / k) / tanh(g) }
        // Close, but for the antialiasing's half-sample delay and smoothing.
        #expect(abs(db(rms(out) / rms(expected))) < 0.3)
        #expect(abs(ratio(out, 3) - ratio(expected, 3)) < 0.1 * ratio(expected, 3))
    }

    @Test func foldsAreBrighterThanSoftClipping() {
        func high(_ x: [Float]) -> Double { (5...11).map { ratio(x, Double($0 * 2 - 1)) }.reduce(0, +) }
        let soft = render(distort(SC_DIST_SOFT, drive: 0.8))
        let fold = render(distort(SC_DIST_FOLD, drive: 0.8))
        #expect(high(fold) > 4 * high(soft))
    }

    @Test func biasAddsEvenHarmonicsWithoutDC() {
        for type in [SC_DIST_SOFT, SC_DIST_FOLD, SC_DIST_RECTIFY] {
            let out = render(distort(type, drive: 0.5, bias: 0.4))
            #expect(ratio(out, 2) > 1e-3, "\(type)")
            let mean = out.reduce(0, +) / Float(out.count)
            #expect(abs(mean) < 0.01, "\(type)")
        }
    }

    /// The rectifier doubles the frequency: its strongest component is the octave.
    @Test func rectifyIsAnOctaveUp() {
        let out = render(distort(SC_DIST_RECTIFY, drive: 0.3))
        #expect(power(out, 880, 48_000) > 10 * power(out, 440, 48_000))
    }

    /// A 4100 Hz sine folded hard: its 11th harmonic (45.1 kHz) aliases to 2.9 kHz, between harmonics. Twice the rate
    /// and ADAA keep it far under the fundamental.
    @Test func foldingAliasesLittle() {
        let out = render(freq: 4100, distort(SC_DIST_TRI_FOLD, drive: 0.6))
        let alias = power(out, 2900, 48_000) / power(out, 4100, 48_000)
        // About -30 dB with no antialiasing, -35 with ADAA alone; -77 at twice the rate.
        #expect(db(Float(alias.squareRoot())) < -60)
    }

    /// The dry signal is delayed as much as the wet: where the shaper does nothing (HARD at the lowest DRIVE, the
    /// tone under its clip), any MIX sounds like the dry signal.
    @Test func dryAndWetLineUp() {
        let plain = render { _ in }
        for mix: Float in [0.3, 0.5, 1] {
            let out = render(distort(SC_DIST_HARD, drive: 0, mix: mix))
            let err = rms(zip(out, plain).map { $0 - $1 })
            #expect(err < 0.05 * rms(plain), "\(mix)")
        }
    }

    /// A new type crossfades: no step bigger than the tone's own steepest.
    @Test func typeChangeIsSmooth() {
        let h = harness(distort(SC_DIST_SOFT, drive: 0.3))
        let before = h.run(seconds: 0.2).l
        let steady = zip(before.dropFirst(), before).map { abs($0 - $1) }.max()!
        h.set(SC_P_DIST_TYPE, SC_DIST_HARD)
        let a = h.run(seconds: 0.05).l
        h.set(SC_P_DIST_TYPE, SC_DIST_FOLD)
        let b = h.run(seconds: 0.05).l
        for out in [before.suffix(1) + a, a.suffix(1) + b] {
            let jump = zip(out.dropFirst(), out).map { abs($0 - $1) }.max()!
            #expect(jump < 2.5 * steady)
        }
    }
}
