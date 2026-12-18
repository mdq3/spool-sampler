import Foundation
import SamplerCore
import Testing

/// LFOs: depth, rate, sync, caliper and START modulation, and LFOs modulating each other.
@Suite struct LfoTests {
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
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SINE)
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
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SINE)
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
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SINE)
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
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SQUARE)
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
        h.set(sc_mod_param(slot, SC_MOD_SHAPE), SC_SHAPE_SINE)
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

    /// One cycle-and-a-bit of a free-running LFO's raw value (SCTrackState.modValues), one value per control block.
    private func lfoTrace(shape: Int, seconds: Double = 1.0) -> [Float] {
        let h = Harness()
        h.set(sc_mod_param(0, SC_MOD_SHAPE), Float(shape))
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), Float(log(40.0) / log(400.0))) // 2 Hz (0.05 Hz · 400^rate)
        var values: [Float] = []
        for _ in 0..<Int(seconds * h.sampleRate / 32) {
            h.run(seconds: 32 / h.sampleRate, chunk: 32)
            values.append(h.state().modValues.0)
        }
        return values
    }

    /// Steps between successive values: the biggest rise, the biggest fall, and how many steps go up.
    private func steps(_ v: [Float]) -> (rise: Float, fall: Float, upShare: Float) {
        let d = zip(v.dropFirst(), v).map { $0 - $1 }
        return (d.max()!, -d.min()!, Float(d.filter { $0 > 0 }.count) / Float(d.count))
    }

    @Test func everyLfoShapeHasItsShape() {
        let mean = { (v: [Float]) in v.reduce(0, +) / Float(v.count) }
        let near1 = { (v: [Float]) in Float(v.filter { abs($0) > 0.9 }.count) / Float(v.count) }
        for shape in 0..<8 {
            let v = lfoTrace(shape: shape)
            let s = steps(v)
            #expect(v.allSatisfy { $0 >= -1.0001 && $0 <= 1.0001 }, "shape \(shape) out of range")
            switch shape {
            case 0: // sine: smooth, full span, spends ~29% of its time beyond ±0.9
                #expect(s.rise < 0.02 && s.fall < 0.02 && v.max()! > 0.99 && v.min()! < -0.99)
                #expect(near1(v) > 0.2 && near1(v) < 0.4)
            case 1: // triangle: smooth, full span, only ~10% beyond ±0.9
                #expect(s.rise < 0.02 && s.fall < 0.02 && v.max()! > 0.98 && v.min()! < -0.98)
                #expect(near1(v) > 0.05 && near1(v) < 0.15)
            case 2: // saw up: climbs, drops back once a cycle
                #expect(s.upShare > 0.95 && s.fall > 1.8 && s.rise < 0.02)
            case 3: // saw down: falls, jumps back up once a cycle
                #expect(s.upShare < 0.05 && s.rise > 1.8 && s.fall < 0.02)
            case 4: // square: only ±1, half each
                #expect(v.allSatisfy { abs(abs($0) - 1) < 1e-6 })
                #expect(abs(mean(v)) < 0.1)
            case 5: // sample and hold: a new level each cycle, flat between
                #expect(Set(v).count <= 4)
                #expect(Set(v).count >= 2)
            case 6: // smooth random: wanders without jumps
                #expect(s.rise < 0.05 && s.fall < 0.05 && v.max()! - v.min()! > 0.05)
            default: // decay: from 1 down towards -1, mostly low (mean about -2/3), back up once a cycle
                #expect(s.upShare < 0.05 && s.rise > 1.8 && v.max()! > 0.95)
                #expect(abs(mean(v) + 0.667) < 0.1)
            }
        }
    }
}
