import Foundation
import SamplerCore
import Testing

/// SYNC (Free / Tempo) on grain DENSITY and delay TIME: a note value at the clock's tempo instead.
@Suite struct TempoSyncTests {
    private func label(_ p: SCParamID, _ v: Int) -> String {
        String(cString: sc_param_choice_label(p, Int32(v)))
    }

    @Test func noteValuesRunInOrderOfLength() {
        let count = Int(SC_NOTE_COUNT)
        // Delay TIME: shortest first (turning up makes it longer); DENSITY: longest first (turning up packs grains).
        let delay = (0..<count).map { sc_note_quarters(SC_G_DELAY_NOTE, Int32($0)) }
        let grain = (0..<count).map { sc_note_quarters(SC_P_GRAIN_NOTE, Int32($0)) }
        #expect(zip(delay, delay.dropFirst()).allSatisfy { $0 < $1 })
        #expect(grain == delay.reversed())
        #expect(label(SC_G_DELAY_NOTE, 0) == "1/64" && label(SC_G_DELAY_NOTE, count - 1) == "1/1")
        #expect(label(SC_P_GRAIN_NOTE, 0) == "1/1" && label(SC_P_GRAIN_NOTE, count - 1) == "1/64")
        // Defaults: a dotted eighth delay (375 ms at 120, as TIME's default), grains on sixteenths.
        let delayDefault = Int32(sc_param_info(SC_G_DELAY_NOTE).defaultValue)
        #expect(label(SC_G_DELAY_NOTE, Int(delayDefault)) == "1/8D" && sc_note_quarters(SC_G_DELAY_NOTE, delayDefault) == 0.75)
        #expect(label(SC_P_GRAIN_NOTE, Int(sc_param_info(SC_P_GRAIN_NOTE).defaultValue)) == "1/16")
        #expect(label(SC_G_DELAY_SYNC, 0) == "Free" && label(SC_G_DELAY_SYNC, 1) == "Tempo")
        #expect(sc_note_quarters(SC_P_GRAIN_DENSITY, 3) == 0)
    }

    private func noteIndex(_ p: SCParamID, _ name: String) -> Float {
        Float((0..<Int(SC_NOTE_COUNT)).first { label(p, $0) == name }!)
    }

    /// Frames since the clock started, at 120 BPM in 4/4.
    private func clockFrames(_ h: Harness) -> Double {
        let c = sc_clock_state(h.engine)
        return (Double(c.bar * c.beatsPerBar + c.beat) + Double(c.beatPhase)) * 24_000
    }

    @Test func syncedGrainsLandOnTheClocksGrid() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_GRAIN_SYNC, 1)
        h.set(SC_P_GRAIN_NOTE, noteIndex(SC_P_GRAIN_NOTE, "1/16")) // 6000 frames
        h.run(seconds: 0.2)
        var seen: UInt32 = 0
        _ = sc_grain_spawns(h.engine, 0, &seen, nil, 0)
        var spawns = 0
        var out = [SCGrainSpawn](repeating: SCGrainSpawn(), count: Int(SC_GRAIN_HISTORY))
        func newSpawns() -> Int { Int(sc_grain_spawns(h.engine, 0, &seen, &out, SC_GRAIN_HISTORY)) }
        for _ in 0..<(48_000 / 32) { // a second, a block at a time: each grain within a block after its sixteenth
            h.run(seconds: 32 / 48_000, chunk: 32)
            let n = newSpawns()
            guard n > 0 else { continue }
            #expect(n == 1)
            let into = clockFrames(h).truncatingRemainder(dividingBy: 6_000)
            #expect(into > 0 && into <= 32.5)
            spawns += n
        }
        #expect(spawns == 8)
        // Free again: DENSITY is grains a second, off the grid.
        h.set(SC_P_GRAIN_SYNC, 0)
        h.set(SC_P_GRAIN_DENSITY, 20)
        h.run(seconds: 1.0)
        #expect(abs(newSpawns() - 20) <= 1)
    }

    @Test func anLfoOnDensityStepsTheNoteValueWhileSynced() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_GRAIN_SYNC, 1)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_GRAIN_DENSITY))
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.5)
        h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), 1) // fast
        var notes = Set<Float>()
        for _ in 0..<40 {
            h.run(seconds: 0.005)
            let v = sc_effective_param(h.engine, 0, SC_P_GRAIN_NOTE)
            #expect(v == v.rounded())
            notes.insert(v)
        }
        #expect(notes.count > 3)
    }

    /// The delay's output after a short loop is sent into it once.
    private func delayOut(seconds: Double = 3, _ setup: (Harness) -> Void) -> [Float] {
        let h = Harness()
        h.dryOnly()
        h.set(SC_G_DELAY_FEEDBACK, 0.5)
        setup(h)
        h.recordSine(seconds: 0.2)
        h.set(SC_P_SEND_DELAY, 1)
        return h.run(seconds: seconds).l
    }

    @Test func syncedDelayTimeIsTheNoteAtTheTempo() {
        let quarter = delayOut {
            $0.set(SC_G_DELAY_SYNC, 1)
            $0.set(SC_G_DELAY_NOTE, noteIndex(SC_G_DELAY_NOTE, "1/4"))
        }
        #expect(rms(quarter) > 0.01)
        #expect(quarter == delayOut { $0.set(SC_G_DELAY_TIME, 500) })
        let dotted = delayOut {
            $0.set(SC_G_TEMPO, 100)
            $0.set(SC_G_DELAY_SYNC, 1)
            $0.set(SC_G_DELAY_NOTE, noteIndex(SC_G_DELAY_NOTE, "1/8D"))
        }
        #expect(dotted == delayOut { $0.set(SC_G_TEMPO, 100); $0.set(SC_G_DELAY_TIME, 450) })
    }

    @Test func aNoteLongerThanTheDelayHoldsIsHalvedOnTheBeat() {
        // 1/1 at 40 BPM is 6 s: it plays as 3 s, a half note.
        func synced(_ note: String) -> [Float] {
            delayOut(seconds: 5) {
                $0.set(SC_G_TEMPO, 40)
                $0.set(SC_G_DELAY_SYNC, 1)
                $0.set(SC_G_DELAY_NOTE, noteIndex(SC_G_DELAY_NOTE, note))
            }
        }
        let whole = synced("1/1")
        #expect(rms(Array(whole[140_000...])) > 0.01) // the first repeat, 3 s on
        #expect(whole == synced("1/2"))
    }
}
