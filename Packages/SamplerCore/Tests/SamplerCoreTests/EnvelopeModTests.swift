import Foundation
import SamplerCore
import Testing

/// Envelope modulators (SC_MOD_TYPE_ENV): each trigger, the envelope's shape, and its reach on a destination.
@Suite struct EnvelopeModTests {

    private func modValue(_ h: Harness, _ slot: Int = 0) -> Float {
        withUnsafeBytes(of: h.state().modValues) { $0.bindMemory(to: Float.self)[slot] }
    }

    /// Slot 0 as an envelope on `trigger`, short enough that each firing is seen apart.
    private func makeEnvelope(_ h: Harness, _ trigger: SCEnvTrigger, attack: Float = 1, decay: Float = 20) {
        h.set(sc_mod_param(0, SC_MOD_TYPE), Float(SC_MOD_TYPE_ENV.rawValue))
        h.set(sc_mod_param(0, SC_MOD_TRIGGER), Float(trigger.rawValue))
        h.set(sc_mod_param(0, SC_MOD_ATTACK), attack)
        h.set(sc_mod_param(0, SC_MOD_DECAY), decay)
        h.run(seconds: 32 / h.sampleRate, chunk: 32) // telemetry: the envelope's value, not the LFO's
    }

    /// Runs a block at a time and returns the frame (since the call) of each time the envelope starts to rise.
    private func firings(_ h: Harness, seconds: Double, input: (Int) -> Float = { _ in 0 }) -> [Int] {
        var out: [Int] = []
        var prev = modValue(h), rising = false
        for b in 0..<Int(seconds * h.sampleRate / 32) {
            h.run(seconds: 32 / h.sampleRate, chunk: 32, input: input)
            let v = modValue(h)
            let up = v > prev + 1e-4 || (v == 1 && prev < 1)
            if up && !rising { out.append(b * 32) }
            rising = up
            prev = v
        }
        return out
    }

    @Test func fieldsAndLabels() {
        let type = sc_mod_param(1, SC_MOD_TYPE), trigger = sc_mod_param(1, SC_MOD_TRIGGER)
        #expect(choiceLabel(type, 0) == "LFO" && choiceLabel(type, 1) == "Envelope")
        #expect((0..<5).map { choiceLabel(trigger, $0) } == ["Level", "Slice", "Clock", "Loop", "Input"])
        #expect(sc_param_info(type).defaultValue == 0) // existing slots stay LFOs
        #expect(sc_param_info(trigger).defaultValue == Float(SC_ENV_LEVEL.rawValue)) // offered in every mode
        let note = sc_mod_param(1, SC_MOD_NOTE)
        #expect(choiceLabel(note, Int(sc_param_info(note).defaultValue)) == "1/4")
        #expect(sc_note_quarters(note, Int32(sc_param_info(note).defaultValue)) == 1)
        #expect(sc_param_info(sc_mod_param(1, SC_MOD_ENV_DEPTH)).isModulatable != 0)
        #expect(destIndex(of: sc_mod_param(3, SC_MOD_ENV_DEPTH)) > 0)
    }

    @Test func attackAndDecayShape() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        makeEnvelope(h, SC_ENV_LOOP, attack: 100, decay: 200)
        // Wait for the loop to wrap (it fires), block by block.
        var guardBlocks = 0
        while modValue(h) == 0 && guardBlocks < 48_000 / 32 {
            h.run(seconds: 32 / 48_000, chunk: 32)
            guardBlocks += 1
        }
        #expect(modValue(h) > 0 && modValue(h) < 0.05)
        h.run(seconds: 0.05, chunk: 32)
        #expect(abs(modValue(h) - 0.5) < 0.05)
        h.run(seconds: 0.05, chunk: 32)
        #expect(modValue(h) > 0.95)
        h.run(seconds: 0.1, chunk: 32) // half way down in time: -30 dB
        #expect(abs(modValue(h) - 0.0316) < 0.01)
        h.run(seconds: 0.11, chunk: 32)
        #expect(modValue(h) < 0.001)
    }

    @Test func sliceFiresAtEachSliceBoundaryInLoopMode() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SLICES, 4)
        makeEnvelope(h, SC_ENV_SLICE)
        h.run(seconds: 0.1)
        let t = firings(h, seconds: 2.0)
        #expect(t.count == 8)
        // A quarter of the loop apart.
        for (a, b) in zip(t, t.dropFirst()) { #expect(abs(b - a - 12_000) <= 64) }
    }

    @Test func sliceFollowsTheSlicesChopPlays() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_SLICES, 8)
        makeEnvelope(h, SC_ENV_SLICE)
        h.run(seconds: 0.1)
        #expect(firings(h, seconds: 1.0).count == 8)
        h.set(SC_P_CHANCE, 0) // no slice plays: nothing fires
        h.run(seconds: 0.05)
        #expect(firings(h, seconds: 1.0).isEmpty)
    }

    @Test func sliceFollowsTheTapeSpeed() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SLICES, 4)
        h.set(SC_P_SPEED, 0.5)
        makeEnvelope(h, SC_ENV_SLICE)
        h.run(seconds: 0.3)
        #expect(firings(h, seconds: 2.0).count == 4) // half the slices a second
    }

    @Test func loopFiresOncePerLoop() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        makeEnvelope(h, SC_ENV_LOOP)
        h.run(seconds: 0.1)
        #expect(firings(h, seconds: 2.0).count == 4)
    }

    @Test func clockFiresOnEachNoteOfTheClock() {
        let h = Harness()
        makeEnvelope(h, SC_ENV_CLOCK)
        h.set(SC_G_TEMPO, 120)
        h.set(SC_G_CLICK_LEVEL, 0)
        h.set(SC_G_CLICK, SC_CLICK_ON) // the clock runs, from the next block
        let quarter = (0..<Int(SC_NOTE_COUNT)).first { choiceLabel(sc_mod_param(0, SC_MOD_NOTE), $0) == "1/4" }!
        let eighth = (0..<Int(SC_NOTE_COUNT)).first { choiceLabel(sc_mod_param(0, SC_MOD_NOTE), $0) == "1/8" }!
        h.set(sc_mod_param(0, SC_MOD_NOTE), Float(quarter))
        let t = firings(h, seconds: 2.0)
        #expect(t.count == 4)
        // Each in the block holding its beat (beats every 24000 frames from the clock's start).
        for f in t { #expect(f % 24_000 < 32) }
        h.set(sc_mod_param(0, SC_MOD_NOTE), Float(eighth))
        #expect(firings(h, seconds: 2.0).count == 8)
        // The clock stopped: nothing fires.
        h.set(SC_G_CLICK, SC_CLICK_OFF)
        h.run(seconds: 0.1)
        #expect(firings(h, seconds: 1.0).isEmpty)
    }

    @Test func levelFiresOnEachHitAboveTheThreshold() {
        let h = Harness()
        h.dryOnly()
        // A 50 ms tone every 250 ms, at -6 dB.
        h.command(SC_CMD_RECORD)
        let sine = h.sine(440, 0.5)
        h.run(seconds: 1.0) { i in i % 12_000 < 2_400 ? sine(i) : 0 }
        h.command(SC_CMD_RECORD)
        makeEnvelope(h, SC_ENV_LEVEL)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        h.run(seconds: 0.1)
        let t = firings(h, seconds: 2.0)
        #expect(t.count == 8)
        for (a, b) in zip(t, t.dropFirst()) { #expect(abs(b - a - 12_000) <= 64) }
        // Above the hits: nothing fires.
        h.set(sc_mod_param(0, SC_MOD_THRESH), -3)
        h.run(seconds: 0.1)
        #expect(firings(h, seconds: 1.0).isEmpty)
    }

    @Test func levelDoesNotRefireOnASustainedSound() {
        let h = Harness()
        h.recordSine(seconds: 1.0) // a steady tone, -6 dB: fires once, when the loop first plays
        makeEnvelope(h, SC_ENV_LEVEL)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        #expect(firings(h, seconds: 2.0).count <= 1)
    }

    /// 50 ms bursts of `tone` every 250 ms, for the input.
    private func bursts(_ tone: @escaping (Int) -> Float) -> (Int) -> Float {
        { i in i % 12_000 < 2_400 ? tone(i) : 0 }
    }

    @Test func inputFiresOnTheMicWithoutRecording() {
        let h = Harness() // an empty track: nothing of its own to hear
        makeEnvelope(h, SC_ENV_INPUT)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        let hits = bursts(h.sine(440, 0.5))
        #expect(firings(h, seconds: 1.9, input: hits).count == 8) // short of the ninth
        #expect(firings(h, seconds: 1.0).isEmpty) // silence
        h.set(sc_mod_param(0, SC_MOD_THRESH), -3) // above the hits
        #expect(firings(h, seconds: 1.0, input: hits).isEmpty)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        h.set(sc_mod_param(0, SC_MOD_TRIGGER), SC_ENV_LEVEL) // the track's own sound: none
        #expect(firings(h, seconds: 1.0, input: hits).isEmpty)
    }

    @Test func inputIgnoresTheTracksOwnLoop() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: bursts(h.sine(440, 0.5)))
        h.command(SC_CMD_RECORD)
        makeEnvelope(h, SC_ENV_INPUT)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        h.run(seconds: 0.3)
        #expect(firings(h, seconds: 1.0).isEmpty)
    }

    @Test func inputFollowsTheRecordSource() {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        // Track 1 plays hits; track 0's envelope listens to what track 0 would record.
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 1.0, input: bursts(h.sine(440, 0.5)))
        h.command(SC_CMD_RECORD, track: 1)
        makeEnvelope(h, SC_ENV_INPUT)
        h.set(sc_mod_param(0, SC_MOD_THRESH), -24)
        h.run(seconds: 0.3)
        #expect(firings(h, seconds: 1.0).isEmpty) // Input: the mic, silent
        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE)
        h.run(seconds: 0.1)
        #expect(firings(h, seconds: 2.0).count == 8) // Resample: the mix, with track 1 in it
        h.command(SC_CMD_STOP, track: 1)
        h.set(SC_G_MONITOR, 0)
        h.run(seconds: 0.5)
        #expect(firings(h, seconds: 1.0, input: bursts(h.sine(440, 0.5))).isEmpty) // and not the mic
    }

    @Test func depthMovesTheDestinationEitherWay() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        makeEnvelope(h, SC_ENV_LOOP, attack: 1, decay: 1000)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_PAN))
        h.set(sc_mod_param(0, SC_MOD_ENV_DEPTH), 0.5)
        h.run(seconds: 0.6, chunk: 32) // it has fired
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) > 0.3)
        h.set(sc_mod_param(0, SC_MOD_ENV_DEPTH), -0.5)
        h.run(seconds: 0.5, chunk: 32)
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) < -0.3)
        // The LFO's DEPTH has no say over an envelope.
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 1)
        h.set(sc_mod_param(0, SC_MOD_ENV_DEPTH), 0)
        h.run(seconds: 0.1, chunk: 32)
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) == 0)
    }
}
