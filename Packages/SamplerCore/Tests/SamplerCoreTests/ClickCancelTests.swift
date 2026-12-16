import Foundation
import SamplerCore
import Testing

/// The metronome click on the speaker, kept out of mic recordings (`ClickCanceller`), in the simulated `EchoRoom`.
@Suite struct ClickCancelTests {
    static let beat = 24_000 // 120 BPM at 48 kHz

    /// dB the click's echo is brought down by in each beat of `take` (`take` minus what was played into the mic), over
    /// the 100 ms from a beat. (From 10 ms in: the take's own 3 ms fade-in at its start isn't the canceller's doing.)
    static func perBeat(_ residue: [Float], _ echo: [Float]) -> [Float] {
        stride(from: 0, to: min(residue.count, echo.count) - beat, by: beat).map { s in
            db(rms(echo[(s + 480)..<(s + 4800)]) / max(rms(residue[(s + 480)..<(s + 4800)]), 1e-9))
        }
    }

    /// The canceller's 64-frame delay taken off the take, and `nearEnd` subtracted.
    static func residue(_ take: [Float], _ nearEnd: (Int) -> Float) -> [Float] {
        (0..<(take.count - 64)).map { take[$0 + 64] - nearEnd($0) }
    }

    /// Overdubbing a stopped loop, with nothing played into the mic: what the dub adds to the loop (its echo and the
    /// click's, left after cancelling) against the loop (dB).
    static func dubFromStopped() -> Float {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 1)
        let chord: (Int) -> Float = { i in
            let t = Double(i) / 48_000
            return 0.2 * Float(sin(2 * .pi * 330 * t) + sin(2 * .pi * 523 * t) + sin(2 * .pi * 1760 * t))
        }
        _ = room.record(track: 0, seconds: 2, nearEnd: chord)
        room.h.command(SC_CMD_STOP)
        room.run(seconds: 0.5)
        let frames = Int(sc_sample_frames(room.engine, 0))
        var before = [Float](repeating: 0, count: frames)
        sc_copy_sample(room.engine, 0, &before, nil, Int32(frames))
        room.h.set(SC_P_DUB_FEEDBACK, 1) // keep the loop as it was: only what the dub adds changes it
        _ = room.record(track: 0, seconds: 4)
        var after = [Float](repeating: 0, count: frames)
        sc_copy_sample(room.engine, 0, &after, nil, Int32(frames))
        let added = zip(after, before).map { $0 - $1 }
        return db(rms(added) / rms(before))
    }

    @Test func dubbingAStoppedLoopAddsLittleToIt() {
        let added = Self.dubFromStopped()
        print("dub from stopped: added \(added) dB")
        #expect(added < -25)
    }

    @Test func clickIsKeptOutOfATake() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 1) // while recording (and its count-in bar)
        let (take, echo) = room.record(track: 0, seconds: 6)
        let r = Self.perBeat(Self.residue(take, { _ in 0 }), echo)
        print("click reduction per beat:", r.map { Int($0) })
        // The count-in is how each accent's echo gets learnt: the take has every click cancelled.
        #expect(r.allSatisfy { $0 > 30 })
    }

    /// Something played into the mic: a held note in step with the beat (940 Hz repeats exactly every beat at 120 BPM,
    /// and sits in the 880 Hz click's band) over breath noise.
    static func heldNote() -> (Int) -> Float {
        var lcg: UInt32 = 7
        let noise = (0..<(7 * 48_000)).map { _ -> Float in
            lcg = lcg &* 1_664_525 &+ 1_013_904_223
            return Float(lcg >> 8) / Float(1 << 23) - 1
        }
        return { i in i < 0 ? 0 : 0.15 * Float(sin(2 * .pi * 940 * Double(i) / 48_000)) + 0.02 * noise[i % noise.count] }
    }

    /// Per beat: the held note's level in `take` against what was played (dB), over the click's 100 ms.
    static func noteLevels(_ take: [Float]) -> [Float] {
        stride(from: 0, to: take.count - 64 - beat, by: beat).map { s in
            db(toneAmplitude(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: 940) / 0.15)
        }
    }

    /// Per downbeat (the 1760 Hz click, clear of the note): what the take holds at the click's pitch (what is left of it,
    /// and of the breath noise there), against the click's echo there (dB).
    static func downbeatReduction(_ take: [Float], _ echo: [Float], firstDownbeat: Int = 0,
                                  freq: Double = 1760) -> [Float] {
        stride(from: firstDownbeat * beat, to: min(take.count - 64, echo.count) - beat, by: 4 * beat).map { s in
            db(toneAmplitude(echo[(s + 480)..<(s + 4800)], freq: freq)
               / max(toneAmplitude(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: freq), 1e-9))
        }
    }

    @Test func playingOverALearntClickKeepsTheCancellingAndThePlaying() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 3) // the click alone (a count-in): learnt
        let voice = Self.heldNote()
        let (take, echo) = room.record(track: 0, seconds: 4, nearEnd: voice)
        // The count-in waits for the next downbeat: the take starts on one.
        let clicks = Self.downbeatReduction(take, echo), note = Self.noteLevels(take)
        print("playing over a learnt click: downbeat reduction", clicks.map { Int($0) }, "note dB", note)
        #expect(clicks.allSatisfy { $0 > 25 })
        #expect(note.allSatisfy { abs($0) < 0.5 }) // the note is left alone (it masks the 880 Hz click's residue)
    }

    @Test func aHeldNoteInStepWithTheBeatIsNotLearnt() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 1)
        // Playing from the first click (of the count-in): the 880 Hz click can't be learnt (it's left in, masked by the note), but
        // nothing of the note gets into its template to be taken out of later beats, nor is the note cut.
        let voice = Self.heldNote()
        let (take, _) = room.record(track: 0, seconds: 6, nearEnd: voice)
        let note = Self.noteLevels(take)
        print("a held note from the start: note dB", note)
        // Cut no more than the edge of a downbeat's cut (1760 Hz, nearly an octave up) reaches while it comes back.
        #expect(note.allSatisfy { abs($0) < 1.2 })
    }

    @Test func loopAndClickAreBothCancelled() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 2)
        room.playBacking()
        // Learn the path and the clicks (the canceller learns the loops' path a little more slowly with the click on:
        // it doesn't learn from where a click's echo isn't yet cancelled well).
        room.run(seconds: 6)
        let (take, echo) = room.record(track: 1, seconds: 2)
        let reduction = db(rms(echo) / rms(take))
        var st = [Float](repeating: 0, count: 8)
        sc_click_cancel_stats(room.engine, &st, 8)
        print("loop + click reduction: \(reduction) dB, click stats \(st)")
        #expect(reduction > 24)
    }

    @Test func relearnsWhenThePathChanges() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 3)
        // The phone is moved: a longer, quieter path.
        room.taps = room.taps.map { (delay: $0.delay + 300, gain: $0.gain * -0.7) }
        room.run(seconds: 5)
        let (take, echo) = room.record(track: 0, seconds: 3)
        let r = Self.perBeat(Self.residue(take, { _ in 0 }), echo)
        var st = [Float](repeating: 0, count: 8)
        sc_click_cancel_stats(room.engine, &st, 8)
        print("click reduction after the move:", r.map { Int($0) }, st)
        #expect(r.allSatisfy { $0 > 25 })
    }

    @Test func offTheSpeakerTheMicIsLeftAlone() {
        let room = EchoRoom()
        sc_set_mute_on_mic_overdub(room.engine, 0) // headphones
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 2)
        let (take, echo) = room.record(track: 0, seconds: 1)
        // No canceller, no delay: the take is what reached the mic.
        #expect(rms(take) > 0.5 * rms(echo))
    }

    // ---- the click's pitch (SC_G_CLICK_PITCH) ----

    static let pitches: [Float] = [-12, -5, 0, 7, 12]

    @Test(arguments: pitches)
    func everyPitchIsKeptOutOfATake(pitch: Float) {
        for distortion: Float in [0, 0.3] { // a phone speaker distorts: the overtones come back too
            let room = EchoRoom(distortion: distortion)
            room.h.set(SC_G_CLICK_PITCH, pitch)
            room.h.set(SC_G_CLICK, 1)
            let (take, echo) = room.record(track: 0, seconds: 4)
            let r = Self.perBeat(Self.residue(take, { _ in 0 }), echo)
            print("pitch \(pitch) distortion \(distortion): reduction", r.map { Int($0) })
            #expect(r.allSatisfy { $0 > 30 })
        }
    }

    /// A note held into the mic over the learnt click (started between clicks), in the plain beat's band (its pitch
    /// plus 60 Hz): left alone, and the click still cancelled.
    @Test(arguments: pitches)
    func everyPitchLeavesANotePlayedOverItAlone(pitch: Float) {
        let hz = 880 * pow(2, Double(pitch) / 12) + 60
        let room = EchoRoom()
        room.h.set(SC_G_CLICK_PITCH, pitch)
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 3.2)
        room.background = { t in 0.15 * Float(sin(2 * .pi * hz * Double(t) / 48_000)) }
        room.run(seconds: 1)
        let (take, echo) = room.record(track: 0, seconds: 3)
        let note = stride(from: 0, to: take.count - 64 - Self.beat, by: Self.beat).map { s in
            db(toneAmplitude(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: hz) / 0.15)
        }
        // Hann-windowed: the note is only a few hundred Hz from the downbeat at -12, and would leak into a plain DFT bin.
        let down = hz * 2 - 120
        let clicks = stride(from: 0, to: min(take.count - 64, echo.count) - Self.beat, by: 4 * Self.beat).map { s in
            db(hannTone(echo[(s + 480)..<(s + 4800)], freq: down)
               / max(hannTone(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: down), 1e-9))
        }
        print("pitch \(pitch): note dB", note.map { ($0 * 10).rounded() / 10 },
              "downbeat reduction", clicks.map { Int($0) })
        #expect(note.allSatisfy { abs($0) < 1 })
        #expect(clicks.allSatisfy { $0 > 25 })
    }

    @Test func changingThePitchRelearnsIt() {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 3) // the ping learnt
        room.h.set(SC_G_CLICK_PITCH, 5)
        room.run(seconds: 2) // a bar at the new pitch: each accent learnt from its first click
        let (take, echo) = room.record(track: 0, seconds: 3)
        let r = Self.perBeat(Self.residue(take, { _ in 0 }), echo)
        var st = [Float](repeating: 0, count: 8)
        sc_click_cancel_stats(room.engine, &st, 8)
        print("after changing the pitch:", r.map { Int($0) }, st)
        #expect(r.allSatisfy { $0 > 30 })
        #expect(st[3] == 0) // started over for the new pitch, not by diverging
    }

    /// A reverberant room: the click's reverb is still there at the end of its window (RT60 0.6 s, out to 250 ms). It is
    /// the click's own (the template has it), not something played: learnt and cancelled as usual.
    @Test func aReverberantRoomIsStillLearnt() {
        let room = EchoRoom()
        var lcg: UInt32 = 77
        for d in stride(from: 3_500, to: 12_000, by: 37) {
            lcg = lcg &* 1_664_525 &+ 1_013_904_223
            let g = 0.5 * 0.12 * Float(pow(10, -3 * Double(d - 600) / (0.6 * 48_000))) // -60 dB over 0.6 s
            room.taps.append((d, (lcg >> 31) == 0 ? g : -g))
        }
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 4)
        let (take, echo) = room.record(track: 0, seconds: 4)
        let r = Self.perBeat(Self.residue(take, { _ in 0 }), echo)
        var st = [Float](repeating: 0, count: 8)
        sc_click_cancel_stats(room.engine, &st, 8)
        print("reverberant room: reduction", r.map { Int($0) }, "stats", st)
        #expect(st[6] == 0) // no click taken for something played
        #expect(r.allSatisfy { $0 > 25 })
    }

    /// A note started right on a downbeat (as the take starts), close to the click's pitch: it isn't learnt as the
    /// downbeat's echo, so it isn't cut on the downbeats after. (pitch, the note's Hz)
    static let notesOnTheClick: [(pitch: Float, hz: Double)] = [
        (0, 1700), (0, 1500), (0, 1380), (0, 1820), // the downbeat at 1760
        (-12, 500), (-12, 820), (-12, 940), (12, 3400), // -12: the plain beat (440) + 60 Hz, and around the downbeat (880)
    ]

    @Test(arguments: notesOnTheClick)
    func aNoteStartedOnTheClickIsNotLearnt(note: (pitch: Float, hz: Double)) {
        let room = EchoRoom()
        room.h.set(SC_G_CLICK_PITCH, note.pitch)
        room.h.set(SC_G_CLICK, 2)
        room.run(seconds: 3) // the click learnt
        let (take, echo) = room.record(track: 0, seconds: 4.2, nearEnd: { i in
            i < 0 ? 0 : 0.15 * Float(sin(2 * .pi * note.hz * Double(i) / 48_000))
        })
        let levels = stride(from: 0, to: take.count - 64 - Self.beat, by: Self.beat).map { s in
            db(hannTone(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: note.hz) / 0.15)
        }
        // The downbeat's own pitch (Hann-windowed, past the note): still cancelled.
        let down = 1760 * pow(2, Double(note.pitch) / 12)
        let clicks = stride(from: 0, to: min(take.count - 64, echo.count) - Self.beat, by: 4 * Self.beat).map { s in
            db(hannTone(echo[(s + 480)..<(s + 4800)], freq: down)
               / max(hannTone(take[(s + 64 + 480)..<(s + 64 + 4800)], freq: down), 1e-9))
        }
        var st = [Float](repeating: 0, count: 8)
        sc_click_cancel_stats(room.engine, &st, 8)
        print("note \(note.hz) Hz on the click (pitch \(note.pitch)): note dB",
              levels.map { ($0 * 10).rounded() / 10 }, "downbeat reduction", clicks.map { Int($0) }, "stats", st)
        #expect(levels.allSatisfy { abs($0) < 0.5 })
        #expect(clicks.allSatisfy { $0 > 25 })
    }
}

/// Amplitude of the `freq` component of `x`, Hann-windowed (little leakage from tones further than a few bins away).
func hannTone(_ x: ArraySlice<Float>, freq: Double, sampleRate: Double = 48_000) -> Float {
    var re = 0.0, im = 0.0
    let n = Double(x.count)
    for (i, v) in x.enumerated() {
        let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / n)
        let a = 2 * .pi * freq * Double(i) / sampleRate
        re += w * Double(v) * cos(a)
        im -= w * Double(v) * sin(a)
    }
    return Float(4 * sqrt(re * re + im * im) / n)
}
