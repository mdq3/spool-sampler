import Foundation
import SamplerCore
import Testing

/// Sequence modulators (SC_MOD_TYPE_SEQ): how each trigger picks the step, the glide between steps, and the reach on a
/// destination.
@Suite struct SequenceModTests {

    private func modValue(_ h: Harness, _ slot: Int = 0) -> Float {
        withUnsafeBytes(of: h.state().modValues) { $0.bindMemory(to: Float.self)[slot] }
    }

    private func modStep(_ h: Harness, _ slot: Int = 0) -> Int {
        withUnsafeBytes(of: h.state().modSteps) { Int($0.bindMemory(to: Int32.self)[slot]) }
    }

    private func step(_ k: Int) -> SCParamID { sc_mod_param(0, SCModField(SC_MOD_STEP1.rawValue + UInt32(k))) }

    /// Slot 0 as a sequence of `values` (the rest of its steps 0) on `trigger`, with no glide unless asked.
    private func makeSequence(_ h: Harness, _ trigger: SCEnvTrigger, _ values: [Float] = [], glide: Float = 0) {
        h.set(sc_mod_param(0, SC_MOD_TYPE), Float(SC_MOD_TYPE_SEQ.rawValue))
        h.set(sc_mod_param(0, SC_MOD_SEQ_TRIGGER), Float(trigger.rawValue))
        h.set(sc_mod_param(0, SC_MOD_GLIDE), glide)
        for (k, v) in values.enumerated() { h.set(step(k), v) }
        h.run(seconds: 32 / h.sampleRate, chunk: 32)
    }

    /// Runs a block at a time and returns each step the sequence moves to, with the frame (since the call) it did.
    private func stepChanges(_ h: Harness, seconds: Double) -> [(step: Int, frame: Int)] {
        var out: [(Int, Int)] = []
        var prev = modStep(h)
        for b in 0..<Int(seconds * h.sampleRate / 32) {
            h.run(seconds: 32 / h.sampleRate, chunk: 32)
            let s = modStep(h)
            if s != prev { out.append((s, b * 32)) }
            prev = s
        }
        return out
    }

    @Test func fieldsAndLabels() {
        let type = sc_mod_param(2, SC_MOD_TYPE)
        #expect(choiceLabel(type, Int(SC_MOD_TYPE_SEQ.rawValue)) == "Sequence")
        #expect(sc_param_info(type).maxValue == Float(SC_MOD_TYPE_COUNT.rawValue - 1))
        // Its own trigger, starting on Loop (an envelope's starts on Level), with the same choices.
        let trigger = sc_mod_param(2, SC_MOD_SEQ_TRIGGER)
        #expect(sc_param_info(trigger).defaultValue == Float(SC_ENV_LOOP.rawValue))
        #expect((0..<5).map { choiceLabel(trigger, $0) } == ["Level", "Slice", "Clock", "Loop", "Input"])
        #expect(sc_param_info(sc_mod_param(2, SC_MOD_TRIGGER)).defaultValue == Float(SC_ENV_LEVEL.rawValue))
        #expect(SC_SEQ_STEPS == 8)
        let last = sc_mod_param(3, SC_MOD_STEP8)
        #expect(last == SC_P_MOD4_STEP8)
        #expect(String(cString: sc_param_info(last).name) == "LFO 4 Step 8")
        #expect(sc_param_info(last).minValue == -1 && sc_param_info(last).maxValue == 1)
        // Steps are drawn, not modulated: not LFO destinations.
        #expect(sc_param_info(last).isModulatable == 0 && destIndex(of: last) == 0)
        // GLIDE is one, like RATE: another slot can move it.
        let glide = sc_mod_param(3, SC_MOD_GLIDE)
        #expect(sc_param_info(glide).isModulatable != 0 && destIndex(of: glide) != 0)
    }

    @Test func otherSlotsHaveNoStep() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.1)
        #expect(modStep(h) == -1)
        h.set(sc_mod_param(0, SC_MOD_TYPE), Float(SC_MOD_TYPE_ENV.rawValue))
        h.run(seconds: 0.1)
        #expect(modStep(h) == -1)
    }

    @Test func loopSpreadsTheStepsOverTheLoop() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        let values: [Float] = [-1, -0.75, -0.5, -0.25, 0.25, 0.5, 0.75, 1]
        makeSequence(h, SC_ENV_LOOP, values)
        let c = stepChanges(h, seconds: 2.0)
        #expect(c.count >= 15)
        for (a, b) in zip(c, c.dropFirst()) {
            #expect(b.step == (a.step + 1) % 8)
            #expect(abs(b.frame - a.frame - 6_000) <= 64) // an eighth of the loop each
        }
        // Each step's value comes out as it is (no glide).
        #expect(modValue(h) == values[modStep(h)])
    }

    @Test func loopFollowsTheTapeSpeedAndDirection() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        makeSequence(h, SC_ENV_LOOP)
        h.set(SC_P_SPEED, 0.5)
        h.run(seconds: 0.3)
        let slow = stepChanges(h, seconds: 2.0)
        for (a, b) in zip(slow, slow.dropFirst()) { #expect(abs(b.frame - a.frame - 12_000) <= 64) }
        h.set(SC_P_SPEED, -1)
        h.run(seconds: 0.3)
        let back = stepChanges(h, seconds: 1.0)
        #expect(back.count >= 7)
        for (a, b) in zip(back, back.dropFirst()) { #expect(b.step == (a.step + 7) % 8) }
    }

    @Test func inputStepsOnWithEachHitOnTheMic() {
        let h = Harness()
        makeSequence(h, SC_ENV_INPUT)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        let sine = h.sine(440, 0.5)
        h.run(seconds: 0.9) { i in i % 12_000 < 2_400 ? sine(i) : 0 }
        #expect(modStep(h) == 3) // the fourth hit
        h.run(seconds: 1.0)
        #expect(modStep(h) == 3) // it waits there
    }

    @Test func sliceTakesTheIndexOfTheSliceChopPlays() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_SLICES, 8)
        h.set(SC_P_ORDER, Float(SC_ORDER_REVERSE.rawValue))
        makeSequence(h, SC_ENV_SLICE)
        h.run(seconds: 0.1)
        let c = stepChanges(h, seconds: 1.0)
        #expect(c.count >= 7)
        // Reverse order plays slices 7, 6, 5…: the steps follow the slices, not the order they fire in.
        for (a, b) in zip(c, c.dropFirst()) { #expect(b.step == (a.step + 7) % 8) }
        // More slices than steps: the slice's index wraps.
        h.set(SC_P_SLICES, 12)
        h.run(seconds: 0.1)
        let w = stepChanges(h, seconds: 1.0)
        #expect(w.contains { $0.step == 0 } && w.allSatisfy { $0.step < 8 })
        // No slice plays: the step holds.
        h.set(SC_P_CHANCE, 0)
        h.run(seconds: 0.2)
        #expect(stepChanges(h, seconds: 1.0).isEmpty)
    }

    @Test func sliceFollowsTheHeadInLoopMode() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SLICES, 4)
        makeSequence(h, SC_ENV_SLICE)
        let c = stepChanges(h, seconds: 2.0)
        for (a, b) in zip(c, c.dropFirst()) {
            #expect(b.step == (a.step + 1) % 4)
            #expect(abs(b.frame - a.frame - 12_000) <= 64)
        }
    }

    @Test func clockCountsNotesFromTheBar() {
        let h = Harness()
        makeSequence(h, SC_ENV_CLOCK)
        let quarter = (0..<Int(SC_NOTE_COUNT)).first { choiceLabel(sc_mod_param(0, SC_MOD_NOTE), $0) == "1/4" }!
        h.set(sc_mod_param(0, SC_MOD_NOTE), Float(quarter))
        h.set(SC_G_TEMPO, 120)
        h.set(SC_G_CLICK_LEVEL, 0)
        h.set(SC_G_CLICK, SC_CLICK_ON)
        let c = stepChanges(h, seconds: 4.5)
        #expect(c.count >= 8)
        // Beat k (every 24000 frames from the clock's start) is step k % 8, in the block holding the beat.
        for x in c {
            #expect(x.frame % 24_000 < 32)
            #expect(x.step == (x.frame / 24_000) % 8 || x.step == (x.frame / 24_000 + 1) % 8)
        }
        for (a, b) in zip(c, c.dropFirst()) { #expect(b.step == (a.step + 1) % 8) }
    }

    @Test func levelStepsOnEachHitAndRestartsOnRetrigger() {
        let h = Harness()
        h.dryOnly()
        // A 50 ms tone every 250 ms, at -6 dB.
        h.command(SC_CMD_RECORD)
        let sine = h.sine(440, 0.5)
        h.run(seconds: 1.0) { i in i % 12_000 < 2_400 ? sine(i) : 0 }
        h.command(SC_CMD_RECORD)
        makeSequence(h, SC_ENV_LEVEL)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        h.run(seconds: 0.1)
        let c = stepChanges(h, seconds: 1.0)
        #expect(c.count == 4)
        for (a, b) in zip(c, c.dropFirst()) {
            #expect(b.step == (a.step + 1) % 8)
            #expect(abs(b.frame - a.frame - 12_000) <= 64)
        }
        // A retrigger starts it from the first step: its first hit (the loop's start) is step 0. (Retriggered well
        // after the last hit, so the level has fallen far enough to fire again.)
        h.run(seconds: 0.1)
        h.command(SC_CMD_RETRIGGER)
        h.run(seconds: 0.03, chunk: 32)
        #expect(modStep(h) == 0)
        h.run(seconds: 0.25, chunk: 32)
        #expect(modStep(h) == 1)
    }

    @Test func glideMovesBetweenStepsOverItsTime() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        makeSequence(h, SC_ENV_LOOP, [0, 1], glide: 100)
        // Wait for the head to cross into step 1.
        var blocks = 0
        while modStep(h) != 1 && blocks < 48_000 / 32 {
            h.run(seconds: 32 / 48_000, chunk: 32)
            blocks += 1
        }
        #expect(modValue(h) < 0.05)
        h.run(seconds: 0.05, chunk: 32)
        #expect(abs(modValue(h) - 0.5) < 0.05)
        h.run(seconds: 0.06, chunk: 32)
        #expect(modValue(h) == 1)
    }

    @Test func depthAndStepsMoveTheDestination() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        makeSequence(h, SC_ENV_LOOP, [1, -1, 1, -1, 1, -1, 1, -1])
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_PAN))
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.5)
        h.set(sc_mod_param(0, SC_MOD_ON), 1)
        var seen: [Int: Float] = [:]
        for _ in 0..<(48_000 / 32) {
            h.run(seconds: 32 / 48_000, chunk: 32)
            seen[modStep(h)] = sc_effective_param(h.engine, 0, SC_P_PAN)
        }
        #expect((seen[0] ?? 0) > 0.5 && (seen[6] ?? 0) > 0.5)
        #expect((seen[1] ?? 0) < -0.5 && (seen[7] ?? 0) < -0.5)
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0)
        h.run(seconds: 0.1, chunk: 32)
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) == 0)
    }
}
