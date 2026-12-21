import Foundation
import SamplerCore
import Testing

/// Envelopes following loudness (SC_MOD_RESPONSE_LOUDNESS): how the value follows a level, from each trigger, and its reach.
@Suite struct LoudnessModTests {

    private func modValue(_ h: Harness) -> Float {
        withUnsafeBytes(of: h.state().modValues) { $0.bindMemory(to: Float.self)[0] }
    }

    private func amp(_ db: Float) -> Float { pow(10, db / 20) }

    private func makeLoudness(_ h: Harness, _ trigger: SCEnvTrigger, thresh: Float = -40, attack: Float = 5,
                              release: Float = 50) {
        h.set(sc_mod_param(0, SC_MOD_TYPE), SC_MOD_TYPE_ENV)
        h.set(sc_mod_param(0, SC_MOD_RESPONSE), SC_MOD_RESPONSE_LOUDNESS)
        h.set(sc_mod_param(0, SC_MOD_TRIGGER), trigger)
        h.set(sc_mod_param(0, SC_MOD_THRESH), thresh)
        h.set(sc_mod_param(0, SC_MOD_ATTACK), attack)
        h.set(sc_mod_param(0, SC_MOD_DECAY), release)
    }

    @Test func fieldsAndLabels() {
        let response = sc_mod_param(3, SC_MOD_RESPONSE)
        #expect((0..<2).map { choiceLabel(response, $0) } == ["Threshold", "Loudness"])
        #expect(sc_param_info(response).defaultValue == Float(SC_MOD_RESPONSE_THRESHOLD.rawValue))
        #expect(response == SC_P_MOD4_RESPONSE && String(cString: sc_param_info(response).name) == "LFO 4 Respond To")
    }

    @Test func otherTriggersStillFire() {
        let h = Harness()
        h.recordSine(seconds: 0.5)
        makeLoudness(h, SC_ENV_LOOP, release: 20)
        var top: Float = 0
        for _ in 0..<1_500 {
            h.run(seconds: 32 / h.sampleRate, chunk: 32)
            top = max(top, modValue(h))
        }
        #expect(top == 1) // fired as the loop wrapped
        h.run(seconds: 0.2)
        #expect(modValue(h) < 0.01) // and fell, though the loop is still loud
    }

    @Test func louderInputMovesItFurther() {
        let h = Harness() // an empty track, not recording
        makeLoudness(h, SC_ENV_INPUT)
        // From THRESH (-40 dB) to 24 dB above it.
        for (level, expected) in [(-46, 0), (-34, 0.25), (-28, 0.5), (-16, 1), (-6, 1)] as [(Float, Float)] {
            h.run(seconds: 0.6, chunk: 32, input: h.sine(440, amp(level)))
            #expect(abs(modValue(h) - expected) < 0.03, "\(level) dB: \(modValue(h))")
        }
        h.run(seconds: 1.0)
        #expect(modValue(h) == 0)
    }

    @Test func aHighThresholdStillReachesTheTop() {
        let h = Harness()
        makeLoudness(h, SC_ENV_INPUT, thresh: -12)
        h.run(seconds: 0.5, input: h.sine(440, amp(-6)))
        #expect(abs(modValue(h) - 0.5) < 0.03)
        h.run(seconds: 0.5, input: h.sine(440, 1))
        #expect(modValue(h) > 0.97)
    }

    @Test func attackAndReleaseSetHowFastItMoves() {
        let h = Harness()
        makeLoudness(h, SC_ENV_INPUT, attack: 300, release: 1000)
        let tone = h.sine(440, amp(-6))
        h.run(seconds: 0.1, chunk: 32, input: tone)
        #expect(abs(modValue(h) - 0.63) < 0.05) // a third of ATTACK: 1 - 1/e
        h.run(seconds: 0.9, chunk: 32, input: tone)
        #expect(modValue(h) > 0.99)
        h.run(seconds: 0.2, chunk: 32)
        #expect(modValue(h) > 0.5) // still letting go
        h.run(seconds: 2.0, chunk: 32)
        #expect(modValue(h) < 0.02)
    }

    @Test func eachTriggerHearsOnlyItsOwn() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        makeLoudness(h, SC_ENV_LEVEL)
        h.run(seconds: 0.5)
        #expect(modValue(h) > 0.95) // the loop, the mic silent
        h.set(sc_mod_param(0, SC_MOD_TRIGGER), SC_ENV_INPUT)
        h.run(seconds: 1.0)
        #expect(modValue(h) == 0)
        h.set(sc_mod_param(0, SC_MOD_TRIGGER), SC_ENV_LEVEL)
        h.command(SC_CMD_STOP)
        h.run(seconds: 2.0, input: h.sine(440, 0.5))
        #expect(modValue(h) == 0) // the loop stopped, the mic loud
    }

    @Test func depthMovesTheDestinationEitherWay() {
        let h = Harness()
        makeLoudness(h, SC_ENV_INPUT)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_PAN))
        h.set(sc_mod_param(0, SC_MOD_ENV_DEPTH), 0.5)
        h.run(seconds: 0.5, input: h.sine(440, 0.5))
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) > 0.9)
        h.set(sc_mod_param(0, SC_MOD_ENV_DEPTH), -0.5)
        h.run(seconds: 0.1, input: h.sine(440, 0.5))
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) < -0.9)
        h.run(seconds: 1.0)
        #expect(sc_effective_param(h.engine, 0, SC_P_PAN) == 0)
    }
}
