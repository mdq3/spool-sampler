import SamplerCore
import Testing

/// The ON switches of the insert effects and LFOs: off bypasses without touching MIX / DEPTH.
@Suite struct OnSwitchTests {
    static let inserts: [(on: SCParamID, mix: SCParamID)] = [
        (SC_P_CRUSH_ON, SC_P_CRUSH_MIX), (SC_P_RING_ON, SC_P_RING_MIX), (SC_P_PITCH_ON, SC_P_PITCH_MIX),
        (SC_P_PHASER_ON, SC_P_PHASER_MIX), (SC_P_CHORUS_ON, SC_P_CHORUS_MIX), (SC_P_FILTER_ON, SC_P_FILTER_MIX),
        (SC_P_COMP_ON, SC_P_COMP_MIX),
    ]

    /// Effects and LFOs start off, with an amount ready to hear; LFOs aim at the first destination.
    @Test func switchDefaults() {
        for (on, mix) in Self.inserts {
            #expect(sc_param_info(on).defaultValue == 0)
            #expect(String(cString: sc_param_choice_label(on, 1)) == "On")
            #expect(sc_param_info(mix).defaultValue > 0)
        }
        for slot: Int32 in 0..<Int32(SC_NUM_MODS) {
            let on = sc_mod_param(slot, SC_MOD_ON)
            #expect(sc_param_info(on).defaultValue == 0)
            #expect(String(cString: sc_param_choice_label(on, 0)) == "Off")
            #expect(sc_param_info(sc_mod_param(slot, SC_MOD_DEST)).defaultValue == 1)
            #expect(sc_param_info(sc_mod_param(slot, SC_MOD_DEPTH)).defaultValue > 0)
        }
    }

    /// A fresh engine (every param at its default) sounds the same as one with every amount at 0.
    @Test func defaultsAreTransparent() {
        func render(fresh: Bool) -> [Float] {
            let h = Harness()
            if fresh {
                for t: Int32 in 0..<Int32(SC_NUM_TRACKS) {
                    for p in 0..<SC_TRACK_PARAM_COUNT.rawValue {
                        let id = SCParamID(rawValue: p)
                        h.set(id, sc_param_info(id).defaultValue, track: t)
                    }
                    h.set(SC_P_REC_BARS, 0, track: t) // a take's length, not its sound: as long as it is recorded
                }
            }
            h.dryOnly()
            h.recordSine(seconds: 0.5)
            return h.run(seconds: 0.3).l
        }
        let plain = render(fresh: false), fresh = render(fresh: true)
        #expect(zip(plain, fresh).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test(arguments: 0..<7)
    func offInsertIsBypassedAndKeepsItsMix(index: Int) {
        let (on, mix) = Self.inserts[index]
        func render(_ switchOn: Bool) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_CRUSH_BITS, 2)
            h.set(SC_P_RING_FREQ, 100)
            h.set(SC_P_PITCH_SHIFT, 7)
            h.set(SC_P_FILTER, -0.6)
            h.set(mix, 1)
            h.set(on, switchOn ? 1 : 0)
            _ = h.run(seconds: 0.05)
            let out = h.run(seconds: 0.3).l
            #expect(h.set(mix, 1) == 1)
            // The UI still sees the MIX the effect would run at.
            #expect(sc_effective_param(h.engine, 0, mix) == 1)
            return out
        }
        let dry: [Float] = {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            _ = h.run(seconds: 0.05)
            return h.run(seconds: 0.3).l
        }()
        let off = render(false), wet = render(true)
        #expect(zip(dry, off).allSatisfy { abs($0 - $1) < 1e-5 })
        let diff = zip(dry, wet).map { $0 - $1 }
        #expect(rms(diff) > 0.01)
    }

    @Test func resetRestartsTheLfos() {
        let h = Harness()
        for t: Int32 in 0..<2 {
            h.set(sc_mod_param(0, SC_MOD_SYNC), 0, track: t)
            h.set(sc_mod_param(0, SC_MOD_RATE), 0.5, track: t)
        }
        h.run(seconds: 0.37)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.7, track: 1) // faster a while: out of phase with track 0
        h.run(seconds: 0.1)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.5, track: 1)
        h.run(seconds: 0.1)
        #expect(abs(h.state(0).modValues.0 - h.state(1).modValues.0) > 0.01)
        for t: Int32 in 0..<2 { h.command(SC_CMD_RESET_LFOS, track: t) }
        h.run(seconds: 0.1)
        #expect(abs(h.state(0).modValues.0 - h.state(1).modValues.0) < 1e-5)
    }

    @Test func destinationCantBeNone() {
        let h = Harness()
        #expect(h.set(sc_mod_param(1, SC_MOD_DEST), 0) == 1)
    }

    @Test func offLfoLeavesItsDestinationAlone() {
        let h = Harness()
        h.dryOnly()
        h.set(sc_mod_param(0, SC_MOD_SHAPE), SC_SHAPE_SQUARE)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), 0.6)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.8)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_LEVEL))
        h.set(sc_mod_param(0, SC_MOD_ON), 0)
        h.recordSine(seconds: 0.5)
        var levels = Set<Float>()
        var lfo = Set<Float>()
        for _ in 0..<30 {
            h.run(seconds: 0.03)
            levels.insert(sc_effective_param(h.engine, 0, SC_P_LEVEL))
            lfo.insert(h.state().modValues.0)
        }
        #expect(levels == [sc_get_param(h.engine, 0, SC_P_LEVEL)])
        #expect(lfo.count >= 2) // still running, in phase for when it comes back on
        h.set(sc_mod_param(0, SC_MOD_ON), 1)
        for _ in 0..<30 {
            h.run(seconds: 0.03)
            levels.insert(sc_effective_param(h.engine, 0, SC_P_LEVEL))
        }
        #expect(levels.count >= 2)
    }

}
