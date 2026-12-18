import Foundation
import SamplerCore
import Testing

/// Where pings start in `x`: samples over `threshold` after at least `gap` quieter ones.
private func onsets(_ x: [Float], threshold: Float = 0.01, gap: Int = 400) -> [Int] {
    var result: [Int] = []
    var quiet = gap
    for (i, v) in x.enumerated() {
        if abs(v) > threshold {
            if quiet >= gap { result.append(i) }
            quiet = 0
        } else {
            quiet += 1
        }
    }
    return result
}

/// Whether pings start at `expected` (give or take the ping's rise to the threshold: it peaks 6 ms in).
private func startsAt(_ found: [Int], _ expected: [Int]) -> Bool {
    found.count == expected.count && zip(found, expected).allSatisfy { $0 >= $1 && $0 - $1 < 288 }
}

@Suite struct ClockTests {
    @Test func idleClockStaysStoppedAndSilent() {
        let h = Harness()
        let out = h.run(seconds: 1)
        #expect(sc_clock_state(h.engine).running == 0)
        #expect(out.l.allSatisfy { $0 == 0 })
    }

    @Test func clickOnTicksEveryBeatFromTheStart() {
        let h = Harness()
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.set(SC_G_TEMPO, 90)
        let out = h.run(seconds: 2.5)
        let beat = 32_000 // 60 / 90 s at 48 kHz
        #expect(startsAt(onsets(out.l), [0, beat, 2 * beat, 3 * beat]))
        #expect(out.l == out.r)
        let s = sc_clock_state(h.engine)
        #expect(s.running == 1 && s.clicking == 1)
    }

    @Test func clockCountsBarsAndBeats() {
        let h = Harness()
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.run(seconds: 2.25) // 4.5 beats at 120 BPM in 4/4
        let s = sc_clock_state(h.engine)
        #expect(s.bar == 1 && s.beat == 0 && s.beatsPerBar == 4)
        #expect(abs(s.beatPhase - 0.5) < 0.01)
    }

    @Test func eighthMetersClickEighthsWithCompoundAccents() {
        let h = Harness()
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.set(SC_G_METER, 8) // 6/8
        let out = h.run(seconds: 3.1) // 120 BPM: an eighth is 12000 frames, a 6/8 bar 1.5 s
        let starts = onsets(out.l)
        #expect(startsAt(starts, Array(stride(from: 0, through: 36_000 * 4, by: 12_000))))
        // Downbeats ping highest, the second group's start (beat 3) in between, the rest lowest.
        func pitch(_ start: Int) -> Double {
            let ping = Array(out.l[start..<(start + 480)])
            return [1760.0, 1320.0, 880.0].max { power(ping, $0, 48_000) < power(ping, $1, 48_000) }!
        }
        #expect(pitch(0) == 1760 && pitch(72_000) == 1760)
        #expect(pitch(36_000) == 1320)
        #expect(pitch(12_000) == 880 && pitch(24_000) == 880)
    }

    @Test func clockStartsWithTheFirstRecordingAndStopsWithTheLastTrack() {
        let h = Harness()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.6)
        #expect(sc_clock_state(h.engine).running == 1)
        #expect(sc_clock_state(h.engine).clicking == 0) // click off by default
        h.command(SC_CMD_RECORD) // the loop plays: the clock keeps going
        h.run(seconds: 0.6)
        #expect(sc_clock_state(h.engine).running == 1)
        #expect(sc_clock_state(h.engine).bar == 0 && sc_clock_state(h.engine).beat == 2)
        h.command(SC_CMD_STOP)
        h.run(seconds: 0.05)
        #expect(sc_clock_state(h.engine).running == 0)
        // Playing again starts over from the downbeat.
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.1)
        let s = sc_clock_state(h.engine)
        #expect(s.running == 1 && s.bar == 0 && s.beat == 0)
    }

    @Test func recClickSoundsOnlyWhileRecording() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_G_CLICK, SC_CLICK_REC)
        h.run(seconds: 0.2)
        #expect(sc_clock_state(h.engine).running == 0)
        h.command(SC_CMD_RECORD)
        let rec = h.run(seconds: 3.1) // a bar of count-in, then recording from 2 s: a beat every 0.5 s
        #expect(startsAt(onsets(rec.l), (0..<7).map { $0 * 24_000 }))
        h.command(SC_CMD_RECORD) // now looping silence, no click
        let after = h.run(seconds: 1.5)
        #expect(after.l[2400...].allSatisfy { abs($0) < 1e-3 })
        #expect(sc_clock_state(h.engine).running == 1 && sc_clock_state(h.engine).clicking == 0)
    }

    @Test func clickIsLeftOutOfResampling() {
        let h = Harness()
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.set(SC_P_REC_SOURCE, SC_REC_RESAMPLE) // record the master mix
        h.recordSine(seconds: 4.2, amp: 0) // silent input; the click plays all along (recording from 2 s)
        h.run(seconds: 0.05)
        let frames = Int(sc_sample_frames(h.engine, 0))
        #expect(frames > 0)
        var l = [Float](repeating: 1, count: frames), r = l
        sc_copy_sample(h.engine, 0, &l, &r, Int32(frames))
        #expect(l.allSatisfy { abs($0) < 1e-6 } && r.allSatisfy { abs($0) < 1e-6 })
    }

    /// The click is ducked with the loops while recording from the mic on the speaker (from the very first click of the
    /// take), but the master volume leaves it alone.
    @Test func clickIsDuckedWithTheLoopsButNotScaledByMaster() {
        func firstPing(speaker: Bool, master: Float) -> Float {
            let h = Harness()
            sc_set_mute_on_mic_overdub(h.engine, speaker ? 1 : 0)
            h.set(SC_G_REC_DUCK, -20)
            h.set(SC_G_REC_ECHO_CANCEL, 0)
            h.set(SC_G_MASTER, master)
            h.set(SC_G_CLICK, SC_CLICK_REC)
            h.set(SC_G_CLICK_LEVEL, 0.6)
            h.command(SC_CMD_RECORD) // from the mic
            let out = h.run(seconds: 0.1)
            return out.l.map(abs).max()!
        }
        let plain = firstPing(speaker: false, master: 1)
        #expect(plain > 0.1)
        #expect(abs(firstPing(speaker: false, master: 0.2) - plain) < 1e-4)
        #expect(abs(firstPing(speaker: true, master: 1) / plain - 0.1) < 1e-3) // -20 dB
    }

    @Test func tempoChangeKeepsThePlaceInTheBeat() {
        let h = Harness()
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.run(seconds: 0.25) // half way through beat 0 at 120 BPM
        h.set(SC_G_TEMPO, 60)
        h.run(seconds: 0.01)
        let s = sc_clock_state(h.engine)
        #expect(s.beat == 0)
        #expect(abs(s.beatPhase - 0.51) < 0.01) // 0.5 of the old beat, then 10 ms of a 1 s beat
    }
}
