import Foundation
import SamplerCore
import Testing

/// The per-track EQ (SC_P_EQ_*): high pass, three bands (bell or shelf), low pass, after the drive.
@Suite struct EqTests {
    /// Deterministic white noise in -amp...amp.
    func noise(_ amp: Float) -> (Int) -> Float {
        { i in
            var x = UInt32(truncatingIfNeeded: i &* 747_796_405 &+ 2_891_336_453)
            x = ((x >> ((x >> 28) &+ 4)) ^ x) &* 277_803_737
            x = (x >> 22) ^ x
            return amp * (Float(x) / Float(UInt32.max) * 2 - 1)
        }
    }

    /// Half a second of a track looping noise, after `setup` (EQ settings) and time to settle. Two calls render the
    /// same noise at the same moments, so their spectra differ only by what `setup` changed.
    func render(_ setup: (Harness) -> Void) -> (out: [Float], sr: Double) {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: noise(0.2))
        h.command(SC_CMD_RECORD)
        setup(h)
        h.run(seconds: 0.2)
        return (h.run(seconds: 0.5).l, h.sampleRate)
    }

    /// dB change at `freq` (mean power within 20 Hz) of `eq` against the same track with the EQ off.
    func gainDB(at freqs: [Double], _ eq: (Harness) -> Void) -> [Double] {
        let dry = render { _ in }
        let wet = render { h in
            h.set(SC_P_EQ_ON, 1)
            eq(h)
        }
        func band(_ x: [Float], _ f: Double) -> Double {
            let bins = stride(from: f - 20, through: f + 20, by: 2).map { power(x, $0, dry.sr) }
            return bins.reduce(0, +) / Double(bins.count)
        }
        return freqs.map { 10 * log10(band(wet.out, $0) / band(dry.out, $0)) }
    }

    @Test func flatSettingsAreTransparent() {
        let g = gainDB(at: [100, 1000, 8000]) { _ in }
        for d in g { #expect(abs(d) < 0.3) }
    }

    @Test func bellBoostsItsBandOnly() {
        let g = gainDB(at: [100, 1000, 10000]) { h in
            h.set(SC_P_EQ_B2_FREQ, 1000)
            h.set(SC_P_EQ_B2_GAIN, 12)
            h.set(SC_P_EQ_B2_Q, 2)
        }
        #expect(abs(g[1] - 12) < 1.0)
        #expect(abs(g[0]) < 1.0)
        #expect(abs(g[2]) < 1.0)
    }

    @Test func shelvesMoveTheirEnds() {
        let g = gainDB(at: [40, 1500, 14000]) { h in
            h.set(SC_P_EQ_B1_SHAPE, 1)
            h.set(SC_P_EQ_B1_FREQ, 150)
            h.set(SC_P_EQ_B1_GAIN, -12)
            h.set(SC_P_EQ_B3_SHAPE, 1)
            h.set(SC_P_EQ_B3_FREQ, 5000)
            h.set(SC_P_EQ_B3_GAIN, 9)
        }
        #expect(g[0] < -9)
        #expect(abs(g[1]) < 1.0)
        #expect(g[2] > 7)
    }

    @Test func highAndLowPassCutTheEnds() {
        let g = gainDB(at: [100, 2000, 14000]) { h in
            h.set(SC_P_EQ_HP_FREQ, 500)
            h.set(SC_P_EQ_LP_FREQ, 4000)
        }
        #expect(g[0] < -20)
        #expect(abs(g[1]) < 1.0)
        #expect(g[2] < -15)
    }

    /// sc_eq_response is the curve the track's EQ actually applies.
    @Test func responseMatchesWhatIsHeard() {
        let freqs: [Double] = [60, 250, 1000, 3000, 9000, 12000]
        let setup: (Harness) -> Void = { h in
            h.set(SC_P_EQ_HP_FREQ, 40)
            h.set(SC_P_EQ_HP_SLOPE, 1) // 24 dB/oct
            h.set(SC_P_EQ_B1_SHAPE, 1)
            h.set(SC_P_EQ_B1_GAIN, 6)
            h.set(SC_P_EQ_B2_FREQ, 900)
            h.set(SC_P_EQ_B2_GAIN, -9)
            h.set(SC_P_EQ_B2_Q, 3)
            h.set(SC_P_EQ_B3_GAIN, 5)
            h.set(SC_P_EQ_LP_FREQ, 12000)
            h.set(SC_P_EQ_LP_Q, 2.5) // resonant: +8 dB at the cutoff
        }
        let heard = gainDB(at: freqs, setup)
        let h = Harness()
        h.set(SC_P_EQ_ON, 1)
        setup(h)
        h.run(seconds: 0.01) // publishes the effective values
        let hz = freqs.map { Float($0) }
        var db = [Float](repeating: 0, count: hz.count)
        sc_eq_response(h.engine, 0, hz, &db, Int32(hz.count))
        for (a, b) in zip(heard, db) { #expect(abs(a - Double(b)) < 0.6, "heard \(a) dB, curve \(b) dB") }
        // Off: flat.
        h.set(SC_P_EQ_ON, 0)
        sc_eq_response(h.engine, 0, hz, &db, Int32(hz.count))
        #expect(db.allSatisfy { $0 == 0 })
    }

    @Test func scopeShowsBothSidesOfTheEq() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: noise(0.3))
        h.command(SC_CMD_RECORD)
        h.set(SC_P_EQ_ON, 1)
        h.set(SC_P_EQ_LP_FREQ, 1000)
        h.run(seconds: 0.2)
        var pre = [Float](repeating: 0, count: Int(SC_SCOPE_SAMPLES))
        var post = pre
        #expect(sc_eq_scope(h.engine, 0, &pre, &post, Int32(pre.count)) == SC_SCOPE_SAMPLES)
        #expect(rms(pre) > 0.05)
        #expect(rms(post) < 0.6 * rms(pre)) // most of white noise's power is above 1 kHz
    }

    @Test func frequenciesUseALogScale() {
        // Half the knob is the geometric middle of 20 Hz – 20 kHz, and the mapping round-trips.
        #expect(abs(sc_norm_to_param(SC_P_EQ_B2_FREQ, 0.5) - 632.5) < 1)
        #expect(abs(sc_param_to_norm(SC_P_EQ_B2_FREQ, 2000) - 0.6667) < 0.001)
        #expect(sc_norm_to_param(SC_P_EQ_B2_FREQ, 0) == 20)
        #expect(sc_norm_to_param(SC_P_EQ_B2_FREQ, 1) == 20000)
    }

    @Test func switchingOffBypassesIt() {
        let g = gainDB(at: [1000]) { h in
            h.set(SC_P_EQ_B2_GAIN, 15)
            h.set(SC_P_EQ_ON, 0)
        }
        #expect(abs(g[0]) < 0.01)
    }

    @Test func switchingIsCrossfaded() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        let sr = h.sampleRate
        h.run(seconds: 1.0, input: { i in 0.3 * Float(sin(Double(i) * 2 * .pi * 1000 / sr)) })
        h.command(SC_CMD_RECORD)
        h.set(SC_P_EQ_B2_FREQ, 1000)
        h.set(SC_P_EQ_B2_GAIN, 12)
        let before = rms(h.run(seconds: 0.2).l.suffix(1000))
        h.set(SC_P_EQ_ON, 1)
        let out = h.run(seconds: 0.05).l
        // Boosted 12 dB, the sine moves at most a fifth of the boosted amplitude per sample; switching the boost in
        // at once would jump by up to three times the unboosted amplitude.
        let maxStep = zip(out, out.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        let boostedPeak: Float = 4 * before * Float(2).squareRoot()
        #expect(maxStep < 0.2 * boostedPeak)
        let after = rms(out.suffix(1000))
        #expect(after > 3.5 * before) // fully boosted by the end
        #expect(after < 4.5 * before)
    }

    @Test func fastModulationStaysBounded() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: noise(0.3))
        h.command(SC_CMD_RECORD)
        h.set(SC_P_EQ_ON, 1)
        h.set(SC_P_EQ_B2_GAIN, 18)
        h.set(SC_P_EQ_B2_Q, 10)
        h.set(SC_P_EQ_B1_GAIN, 18)
        h.set(SC_P_EQ_B3_SHAPE, 1)
        h.set(SC_P_EQ_B3_GAIN, 18)
        h.set(SC_P_EQ_LP_FREQ, 3000)
        let dests = [SC_P_EQ_B2_FREQ, SC_P_EQ_HP_FREQ, SC_P_EQ_LP_FREQ, SC_P_EQ_B3_FREQ]
        for (slot, dest) in dests.enumerated() {
            let idx = (1...sc_mod_dest_count()).first { sc_mod_dest_param($0) == dest }!
            h.set(sc_mod_param(Int32(slot), SC_MOD_DEST), Float(idx))
            h.set(sc_mod_param(Int32(slot), SC_MOD_ON), 1)
            h.set(sc_mod_param(Int32(slot), SC_MOD_SYNC), 0)
            h.set(sc_mod_param(Int32(slot), SC_MOD_RATE), 1) // fastest
            h.set(sc_mod_param(Int32(slot), SC_MOD_DEPTH), 1)
            h.set(sc_mod_param(Int32(slot), SC_MOD_SHAPE), 4) // square: jumps every half cycle
        }
        let out = h.run(seconds: 2.0)
        #expect(out.l.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        #expect(out.r.allSatisfy { $0.isFinite && abs($0) <= 1.0 })
        #expect(rms(out.l) > 0.01)
    }

    @Test func onIsASwitch() {
        #expect(sc_param_choice_label(SC_P_EQ_ON, 0).map { String(cString: $0) } == "Off")
        #expect(sc_param_choice_label(SC_P_EQ_ON, 1).map { String(cString: $0) } == "On")
        #expect(sc_param_choice_label(SC_P_EQ_B1_SHAPE, 1).map { String(cString: $0) } == "On") // SHELF
        #expect(sc_param_choice_label(SC_P_EQ_B3_SHAPE, 0).map { String(cString: $0) } == "Off") // a bell
    }

    /// sc_eq_curve: the curve from a set of values, whole (as sc_eq_response gives it) or one stage alone; the stages
    /// add up to the whole, and each node sits on its own stage (a bell at its gain, a pass 3 dB down at its corner).
    @Test func curveFromValuesSplitsIntoStages() {
        let h = Harness()
        h.set(SC_P_EQ_ON, 1)
        h.set(SC_P_EQ_HP_FREQ, 80)
        h.set(SC_P_EQ_B1_SHAPE, 1)
        h.set(SC_P_EQ_B1_GAIN, -4)
        h.set(SC_P_EQ_B2_FREQ, 1500)
        h.set(SC_P_EQ_B2_GAIN, 8)
        h.set(SC_P_EQ_LP_FREQ, 9000)
        h.run(seconds: 0.01)
        var params = [Float](repeating: 0, count: Int(SC_TRACK_PARAM_COUNT.rawValue))
        for i in params.indices { params[i] = sc_get_param(h.engine, 0, SCParamID(rawValue: UInt32(i))) }
        let hz: [Float] = [30, 80, 200, 1500, 5000, 9000, 16000]
        func curve(_ stage: Int32, _ at: [Float] = hz) -> [Float] {
            var db = [Float](repeating: 0, count: at.count)
            sc_eq_curve(params, h.sampleRate, stage, at, &db, Int32(at.count))
            return db
        }
        var live = [Float](repeating: 0, count: hz.count)
        sc_eq_response(h.engine, 0, hz, &live, Int32(hz.count))
        let whole = curve(-1)
        for (a, b) in zip(whole, live) { #expect(abs(a - b) < 0.01) }
        let stages = (0..<SC_EQ_STAGE_COUNT).map { curve(Int32($0)) }
        for i in hz.indices {
            #expect(abs(stages.map { $0[i] }.reduce(0, +) - whole[i]) < 0.01)
        }
        #expect(abs(curve(2, [1500])[0] - 8) < 0.01)
        #expect(abs(curve(0, [80])[0] + 3.01) < 0.05)
        #expect(abs(curve(4, [9000])[0] + 3.01) < 0.05)
        #expect(curve(3).allSatisfy { abs($0) < 0.001 }) // band 3 at 0 dB
    }

    /// A pass's resonance (Q) sets its gain at the cutoff: 0.707 is 3 dB down, higher peaks there; off ignores it.
    @Test func passResonancePeaksAtTheCutoff() {
        var params = [Float](repeating: 0, count: Int(SC_TRACK_PARAM_COUNT.rawValue))
        for i in params.indices { params[i] = sc_param_info(SCParamID(rawValue: UInt32(i))).defaultValue }
        func db(_ stage: Int32, _ hz: Float) -> Float {
            var out: Float = 0
            sc_eq_curve(params, 48_000, stage, [hz], &out, 1)
            return out
        }
        #expect(abs(params[Int(SC_P_EQ_HP_Q.rawValue)] - 0.7071) < 0.001)
        #expect(abs(db(0, 1000)) < 0.001) // off: flat, whatever its Q
        params[Int(SC_P_EQ_HP_FREQ.rawValue)] = 200
        for q: Float in [0.5, 0.7071, 2, 6] {
            params[Int(SC_P_EQ_HP_Q.rawValue)] = q
            #expect(abs(db(0, 200) - 20 * log10(q)) < 0.05)
        }
        params[Int(SC_P_EQ_LP_FREQ.rawValue)] = 4000
        params[Int(SC_P_EQ_LP_Q.rawValue)] = 4
        #expect(abs(db(4, 4000) - 20 * log10(4)) < 0.05)
        #expect(db(4, 16000) < -12)
    }

    /// 24 dB/oct cuts twice as steeply past the cutoff as 12, and still has its Q as its gain at the cutoff (so the
    /// node stays where it was); the low pass too.
    @Test func slopeDoublesTheCut() {
        var params = [Float](repeating: 0, count: Int(SC_TRACK_PARAM_COUNT.rawValue))
        for i in params.indices { params[i] = sc_param_info(SCParamID(rawValue: UInt32(i))).defaultValue }
        func db(_ stage: Int32, _ hz: Float) -> Float {
            var out: Float = 0
            sc_eq_curve(params, 48_000, stage, [hz], &out, 1)
            return out
        }
        params[Int(SC_P_EQ_HP_FREQ.rawValue)] = 1000
        params[Int(SC_P_EQ_LP_FREQ.rawValue)] = 4000
        let gentle = (hp: db(0, 250), lp: db(4, 16000))
        #expect(abs(gentle.hp + 24) < 1)  // two octaves below: 12 dB/oct
        params[Int(SC_P_EQ_HP_SLOPE.rawValue)] = 1
        params[Int(SC_P_EQ_LP_SLOPE.rawValue)] = 1
        #expect(abs(db(0, 250) + 48) < 1) // 24 dB/oct
        #expect(db(4, 16000) < gentle.lp - 18)
        #expect(abs(db(0, 4000)) < 0.1)   // flat above it (Butterworth)
        for q: Float in [0.5, 0.7071, 3] {
            params[Int(SC_P_EQ_HP_Q.rawValue)] = q
            params[Int(SC_P_EQ_LP_Q.rawValue)] = q
            #expect(abs(db(0, 1000) - 20 * log10(q)) < 0.05)
            #expect(abs(db(4, 4000) - 20 * log10(q)) < 0.05)
        }
        #expect(sc_param_choice_label(SC_P_EQ_HP_SLOPE, 1).map { String(cString: $0) } == "24 dB")
        #expect(sc_param_info(SC_P_EQ_LP_SLOPE).isModulatable == 0)
    }

    /// Changing the slope while it plays glides, with no click.
    @Test func slopeChangeIsSmooth() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        let sr = h.sampleRate
        h.run(seconds: 1.0, input: { i in 0.5 * Float(sin(Double(i) * 2 * .pi * 200 / sr)) })
        h.command(SC_CMD_RECORD)
        h.set(SC_P_EQ_ON, 1)
        h.set(SC_P_EQ_HP_FREQ, 400)
        let steady = h.run(seconds: 0.2).l.suffix(2000)
        let before = rms(Array(steady))
        let steadyStep = zip(steady, steady.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        h.set(SC_P_EQ_HP_SLOPE, 1)
        let out = h.run(seconds: 0.1).l
        let maxStep = zip(out, out.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(maxStep < 1.3 * steadyStep, "step \(maxStep) vs \(steadyStep)")
        let after = rms(Array(out.suffix(1000)))
        #expect(after < 0.4 * before) // an octave below: about 12 dB further down
        #expect(after > 0.15 * before)
    }
}
