import Foundation
import SamplerCore
import Testing

/// The compressor insert (SC_FX_COMP): its curve, timing, MAKEUP and MIX, and its sidechain keys (the clock, another
/// track).
@Suite struct CompressorTests {
    private func label(_ p: SCParamID, _ v: Int) -> String { String(cString: sc_param_choice_label(p, Int32(v))) }

    private func db(_ x: Float) -> Float { 20 * log10(x) }

    /// A track playing a 440 Hz sine at `amp`, with the compressor at MIX 1 and the given settings.
    private func compressed(amp: Float, thresh: Float = -18, ratio: Float = 4, makeup: Float = 0, mix: Float = 1,
                            seconds: Double = 0.5) -> [Float] {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0, amp: amp)
        h.set(SC_P_COMP_THRESH, thresh)
        h.set(SC_P_COMP_RATIO, ratio)
        h.set(SC_P_COMP_MAKEUP, makeup)
        h.set(SC_P_COMP_MIX, mix)
        h.run(seconds: 0.4) // settles
        return h.run(seconds: seconds).l
    }

    @Test func paramsAndLabels() {
        #expect((0..<6).map { label(SC_P_COMP_KEY, $0) } == ["Self", "Clock", "T1", "T2", "T3", "T4"])
        #expect(sc_param_info(SC_P_COMP_KEY).maxValue == Float(SC_COMP_KEY_TRACK1.rawValue) + Float(SC_NUM_TRACKS) - 1)
        #expect(label(SC_P_COMP_NOTE, Int(sc_param_info(SC_P_COMP_NOTE).defaultValue)) == "1/4")
        #expect(sc_note_quarters(SC_P_COMP_NOTE, Int32(sc_param_info(SC_P_COMP_NOTE).defaultValue)) == 1)
        #expect(sc_param_info(SC_P_COMP_RATIO).unit == SC_UNIT_RATIO)
        #expect(sc_param_info(SC_P_COMP_ON).defaultValue == 0)
        for p in [SC_P_COMP_THRESH, SC_P_COMP_RATIO, SC_P_COMP_ATTACK, SC_P_COMP_RELEASE, SC_P_COMP_MAKEUP, SC_P_COMP_MIX] {
            #expect(destIndex(of: p) > 0)
        }
        for p in [SC_P_COMP_KEY, SC_P_COMP_NOTE] { #expect(destIndex(of: p) == 0) }
    }

    /// −6 dBFS into THRESH −18, RATIO 4: 12 dB over, so about 9 dB off at the top of the curve (a peak detector
    /// releasing between a sine's peaks gives back a little).
    @Test func loudSignalFollowsTheCurve() {
        let dry = rms(compressed(amp: 0.5, mix: 0))
        let wet = rms(compressed(amp: 0.5))
        let reduction = db(dry) - db(wet)
        #expect(reduction > 7.5 && reduction < 9.5, "reduction \(reduction) dB")
        // A higher ratio takes more off.
        #expect(db(dry) - db(rms(compressed(amp: 0.5, ratio: 20))) > reduction + 1.5)
    }

    /// Below the knee the compressor leaves the signal exactly as it was.
    @Test func quietSignalIsUntouched() {
        let dry = compressed(amp: 0.04, mix: 0), wet = compressed(amp: 0.04)
        #expect(zip(dry, wet).allSatisfy { $0 == $1 })
    }

    @Test func makeupAndMix() {
        let dry = db(rms(compressed(amp: 0.5, mix: 0)))
        let wet = db(rms(compressed(amp: 0.5)))
        let madeUp = db(rms(compressed(amp: 0.5, makeup: 6)))
        #expect(abs(madeUp - wet - 6) < 0.3)
        let half = db(rms(compressed(amp: 0.5, mix: 0.5)))
        #expect(half > wet + 1 && half < dry - 1)
    }

    /// Gain reduction rises over about ATTACK and falls back over about RELEASE.
    @Test func attackAndReleaseTimes() {
        let h = Harness()
        h.dryOnly()
        // A loop: 0.5 s of silence, then 0.5 s of a loud tone.
        let sine = h.sine(440, 0.9)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0) { i in i % 48_000 < 24_000 ? 0 : sine(i) }
        h.command(SC_CMD_RECORD)
        h.set(SC_P_COMP_MIX, 1)
        h.set(SC_P_COMP_THRESH, -24)
        h.set(SC_P_COMP_ATTACK, 20)
        h.set(SC_P_COMP_RELEASE, 60) // back to nothing within the silence
        // Block by block over three loops: the gain reduction after each.
        var gr: [Float] = []
        for _ in 0..<(3 * 48_000 / 32) {
            h.run(seconds: 32 / 48_000, chunk: 32)
            gr.append(h.state().compReduction)
        }
        // The second loop's tone (the second half of each loop).
        let loop = 48_000 / 32
        // (Searched from a little before it: the first loop's reduction is still dying away until then.)
        let onset = gr[(loop + loop / 2 - 50)...].firstIndex { $0 > 0.3 }!
        let top = gr[(onset + 600)...(onset + 740)].max()!
        #expect(top > 10)
        let reach = gr[onset...].firstIndex { $0 > 0.632 * top }! - onset
        let attackMs = Float(reach * 32) / 48
        #expect(attackMs > 8 && attackMs < 35, "attack \(attackMs) ms")
        // It ends with the loop's wrap (back to silence): the first block of the next loop.
        let releaseStart = onset + 750
        let fromTop = gr[releaseStart]
        let gone = gr[releaseStart...].firstIndex { $0 < 0.368 * fromTop }
        if let gone {
            let releaseMs = Float((gone - releaseStart) * 32) / 48
            #expect(releaseMs > 40 && releaseMs < 90, "release \(releaseMs) ms")
        } else {
            Issue.record("gain reduction never released")
        }
    }

    /// Keyed by the clock, a steady tone ducks on every NOTE and swells back between.
    @Test func clockKeyPumps() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0, amp: 0.1) // well under THRESH: its own level doesn't matter
        h.set(SC_P_COMP_MIX, 1)
        h.set(SC_P_COMP_KEY, Float(SC_COMP_KEY_CLOCK.rawValue))
        h.set(SC_P_COMP_THRESH, -24)
        h.set(SC_P_COMP_RELEASE, 100)
        h.set(SC_G_TEMPO, 120)
        h.set(SC_G_CLICK_LEVEL, 0)
        h.set(SC_G_CLICK, 2) // the clock runs from the next block: beats every 24000 frames
        var gr: [Float] = []
        for _ in 0..<(2 * 48_000 / 32) {
            h.run(seconds: 32 / 48_000, chunk: 32)
            gr.append(h.state().compReduction)
        }
        // 18 dB at full (0 dBFS is 24 over THRESH at 4:1); each beat's duck peaks soon after it.
        let beatBlocks = 24_000 / 32
        for b in 0..<4 {
            let window = gr[(b * beatBlocks)..<(b * beatBlocks + 100)]
            #expect(window.max()! > 14, "beat \(b): \(window.max()!) dB")
            // Back up before the next beat.
            #expect(gr[(b + 1) * beatBlocks - 2] < 1.5)
        }
        // Clock stopped: no more ducks.
        h.set(SC_G_CLICK, 0)
        h.command(SC_CMD_STOP) // nothing plays: the clock stops
        h.run(seconds: 1.0)
        #expect(h.state().compReduction < 0.1)
    }

    /// Track 2 keyed by track 1 ducks while track 1 sounds, and not once track 1 is muted. A track keyed by its own
    /// number hears nothing.
    @Test func trackKeyDucksAnotherTrack() {
        let h = Harness()
        h.dryOnly(track: 0)
        h.dryOnly(track: 1)
        h.recordSine(seconds: 0.5, track: 0, amp: 0.5)
        h.recordSine(seconds: 0.5, track: 1, amp: 0.05)
        h.set(SC_P_COMP_MIX, 1, track: 1)
        h.set(SC_P_COMP_KEY, Float(SC_COMP_KEY_TRACK1.rawValue), track: 1)
        h.run(seconds: 0.3)
        #expect(h.state(1).compReduction > 3)
        h.set(SC_P_MUTE, 1, track: 0)
        h.run(seconds: 1.0)
        #expect(h.state(1).compReduction < 0.1)
        h.set(SC_P_MUTE, 0, track: 0)
        h.set(SC_P_COMP_KEY, Float(SC_COMP_KEY_TRACK1.rawValue) + 1, track: 1) // itself
        h.run(seconds: 1.0)
        #expect(h.state(1).compReduction < 0.1)
    }

    /// Switched off (or at MIX 0) it reports no gain reduction.
    @Test func offReportsNoReduction() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5, amp: 0.9)
        h.set(SC_P_COMP_MIX, 1)
        h.run(seconds: 0.2)
        #expect(h.state().compReduction > 3)
        h.set(SC_P_COMP_ON, 0)
        h.run(seconds: 0.1)
        #expect(h.state().compReduction == 0)
    }
}
