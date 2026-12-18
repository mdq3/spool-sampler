import Foundation
import SamplerCore
import Testing

/// The source modes: Chop slices and Grain clouds.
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
        h.set(SC_P_ORDER, SC_ORDER_RANDOM)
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

    /// Grains of a recorded tone in Grain mode, played at once.
    private func grainHarness(spray: Float, spread: Float) -> Harness {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue))
        h.set(SC_P_GRAIN_POS, 0.5)
        h.set(SC_P_GRAIN_SPRAY, spray)
        h.set(SC_P_GRAIN_SPREAD, spread)
        h.set(SC_P_GRAIN_SIZE, 100)
        h.set(SC_P_GRAIN_DENSITY, 20)
        return h
    }

    @Test func grainSprayZeroSpawnsAtPos() {
        let h = grainHarness(spray: 0, spread: 0)
        var seen: UInt32 = 0
        var out = [SCGrainSpawn](repeating: SCGrainSpawn(), count: Int(SC_GRAIN_HISTORY))
        _ = sc_grain_spawns(h.engine, 0, &seen, nil, 0)
        h.run(seconds: 0.5)
        let n = Int(sc_grain_spawns(h.engine, 0, &seen, &out, SC_GRAIN_HISTORY))
        #expect(n >= 8)
        #expect(out.prefix(n).allSatisfy { abs($0.position - 0.5) < 0.001 })
    }

    @Test func grainSpreadPansGrainsApart() {
        func sideDifference(spread: Float) -> Float {
            let h = grainHarness(spray: 0.3, spread: spread)
            _ = h.run(seconds: 0.2)
            let out = h.run(seconds: 1.0)
            return rms(zip(out.l, out.r).map { $0 - $1 }) / rms(out.l + out.r)
        }
        #expect(sideDifference(spread: 0) < 1e-4) // every grain in the middle
        #expect(sideDifference(spread: 1) > 0.1)
    }
}
