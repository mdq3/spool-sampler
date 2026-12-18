import Foundation
import SamplerCore
import Testing

/// Record sources other than a plain mic take: resampling the master mix, and the mic overdub's mute and duck.
@Suite struct RecordSourceTests {
    @Test func resampleRecordsMasterOutput() {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        h.recordSine(seconds: 0.5, track: 0)
        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE, track: 1)
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.5)
        h.command(SC_CMD_RECORD, track: 1)
        h.command(SC_CMD_CLEAR, track: 0)
        let out = h.run(seconds: 0.5)
        #expect(h.state(1).status == SC_TRACK_PLAYING)
        #expect(rms(out.l) > 0.02)
    }

    /// iOS hands us 240-frame buffers (5 ms at 48 kHz), which end on a partial 32-frame block.
    /// The resampled recording must still be a clean, contiguous copy of the master.
    @Test(arguments: [240, 256, 100])
    func resampleIsContiguousWithOddBufferSizes(chunk: Int) {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        h.command(SC_CMD_RECORD, track: 0)
        h.run(seconds: 0.5, chunk: chunk, input: h.sine(440, 0.5))
        h.command(SC_CMD_RECORD, track: 0)
        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE, track: 1)
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.5, chunk: chunk)
        h.command(SC_CMD_RECORD, track: 1)
        h.command(SC_CMD_CLEAR, track: 0)
        let out = h.run(seconds: 0.4, chunk: chunk).l
        let body = Array(out[2400..<18000]) // skip the loop start, stay clear of the wrap
        #expect(rms(body) > 0.02)
        // A 440 Hz sine's second difference is tiny; stale samples spliced in are not.
        var maxD2: Float = 0
        for i in 1..<(body.count - 1) { maxD2 = max(maxD2, abs(body[i + 1] - 2 * body[i] + body[i - 1])) }
        #expect(maxD2 < 0.01)
    }

    /// Overdubbing a track from resample must not feed its own output back into itself (runaway feedback):
    /// the loop decays by the dub feedback each pass instead of growing.
    @Test func resampleOverdubExcludesOwnOutput() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5, track: 0, amp: 0.3)
        let original = rms(Array(h.run(seconds: 0.4).l[2400...]))
        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE)
        h.command(SC_CMD_RECORD) // loop -> overdub
        h.run(seconds: 2.5) // five passes
        h.command(SC_CMD_RECORD) // overdub -> loop
        let after = rms(Array(h.run(seconds: 0.4).l[2400...]))
        #expect(after < original * 0.7, "\(after) vs \(original)")
    }

    /// With the speaker duck on at its deepest, a mic overdub all but silences the output (and only then); a resample
    /// overdub doesn't.
    @Test func micOverdubMutesOutput() {
        let h = Harness()
        h.dryOnly()
        sc_set_mute_on_mic_overdub(h.engine, 1)
        h.set(SC_G_REC_DUCK, -60)
        h.recordSine(seconds: 0.5, amp: 0.3)
        #expect(rms(h.run(seconds: 0.2).l) > 0.05)
        h.command(SC_CMD_RECORD) // loop -> overdub (mic)
        let dub = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 1)
        #expect(rms(Array(dub[960...])) < 1e-3)
        h.command(SC_CMD_RECORD) // overdub -> loop
        let after = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 0)
        #expect(rms(Array(after[2400...])) > 0.05)

        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE)
        h.command(SC_CMD_RECORD) // resample overdub: stays audible
        #expect(rms(Array(h.run(seconds: 0.2).l[960...])) > 0.02)
        h.command(SC_CMD_RECORD)

        // Recording another track from the mic mutes the playing ones too, then they come back.
        h.set(SC_P_REC_SOURCE, SC_REC_INPUT)
        h.command(SC_CMD_RECORD, track: 1)
        let rec = h.run(seconds: 0.3).l
        #expect(sc_output_muted(h.engine) == 1)
        #expect(rms(Array(rec[960...])) < 1e-3)
        h.command(SC_CMD_RECORD, track: 1)
        h.set(SC_P_LEVEL, 0, track: 1) // only hear track 0
        #expect(rms(Array(h.run(seconds: 0.3).l[2400...])) > 0.05)

        sc_set_mute_on_mic_overdub(h.engine, 0)
        h.command(SC_CMD_RECORD) // mute off: mic overdub stays audible
        #expect(rms(Array(h.run(seconds: 0.2).l[960...])) > 0.02)
    }

    /// The record duck lowers the output by its depth during a mic overdub; switched off, the output stays at full level.
    @Test func micOverdubDucksOutput() {
        let h = Harness()
        h.dryOnly()
        sc_set_mute_on_mic_overdub(h.engine, 1)
        h.set(SC_G_REC_DUCK, -20)
        h.recordSine(seconds: 0.5, amp: 0.3)
        let full = rms(Array(h.run(seconds: 0.4).l[2400...]))
        h.command(SC_CMD_RECORD) // loop -> overdub (mic, silent input)
        let ducked = rms(Array(h.run(seconds: 0.3).l[2400...]))
        #expect(sc_output_muted(h.engine) == 1)
        #expect(abs(ducked / full - 0.1) < 0.02, "\(ducked) vs \(full)")
        h.command(SC_CMD_RECORD) // overdub -> loop: back up (the overdub's feedback has faded the loop a little)
        let back = rms(Array(h.run(seconds: 0.4).l[2400...]))
        #expect(sc_output_muted(h.engine) == 0)
        #expect(back > ducked * 5, "\(back) vs \(ducked)")

        h.set(SC_G_REC_DUCK_ON, 0)
        h.command(SC_CMD_RECORD) // overdub with the duck off: no duck
        let unducked = rms(Array(h.run(seconds: 0.3).l[2400...]))
        #expect(sc_output_muted(h.engine) == 0)
        #expect(unducked > back * 0.8, "\(unducked) vs \(back)")
        h.command(SC_CMD_RECORD)
    }

    /// At default levels a resampled loop plays back as loud as its source, generation after generation.
    @Test func resampleKeepsLoudness() {
        let h = Harness()
        for t: Int32 in 0..<3 { h.dryOnly(track: t) }
        h.recordSine(seconds: 0.5, track: 0, amp: 0.3)
        let original = rms(Array(h.run(seconds: 0.4).l[2400...]))
        var source: Int32 = 0
        for dest: Int32 in 1...2 {
            h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE, track: dest)
            h.command(SC_CMD_RECORD, track: dest)
            h.run(seconds: 0.5)
            h.command(SC_CMD_RECORD, track: dest)
            h.command(SC_CMD_CLEAR, track: source)
            let gen = rms(Array(h.run(seconds: 0.4).l[2400...]))
            #expect(abs(20 * log10(gen / original)) < 0.5, "generation \(dest): \(gen) vs \(original)")
            source = dest
        }
    }

    @Test func stereoInputIsRecordedInStereo() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: h.sine(440, 0.3), inputR: h.sine(660, 0.3))
        h.command(SC_CMD_RECORD)
        _ = h.run(seconds: 0.1)
        let out = h.run(seconds: 0.5)
        let sr = h.sampleRate
        #expect(power(out.l, 440, sr) > 1000 * power(out.l, 660, sr)) // each side keeps its own tone
        #expect(power(out.r, 660, sr) > 1000 * power(out.r, 440, sr))
    }
}
