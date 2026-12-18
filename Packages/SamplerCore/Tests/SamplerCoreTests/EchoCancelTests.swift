import Foundation
import SamplerCore
import Testing

/// A phone with its speaker playing into its own mic: what the engine sends out comes back into the mic after a
/// delay, with a few room reflections (optionally through a slightly distorting speaker), plus whatever is played
/// into the mic and a little noise. With `twoSpeakers`, left and right play from two speakers (like an iPhone's
/// earpiece and bottom speaker), each with its own path to the mic; otherwise one speaker plays their mix.
final class EchoRoom {
    let h = Harness()
    var engine: OpaquePointer { h.engine }
    private(set) var outL: [Float] = [], outR: [Float] = [] // everything sent to the speaker(s)
    private(set) var frame = 0
    var taps: [(delay: Int, gain: Float)]
    /// The second speaker's path (two speakers only).
    var tapsR: [(delay: Int, gain: Float)]
    let twoSpeakers: Bool
    let distortion: Float
    /// Played into the mic all the time (by room frame), on top of any `nearEnd`: e.g. a note held from before a take.
    var background: ((Int) -> Float)?
    private var rng = SeededGenerator(seed: 0xEC40)

    /// The direct path after `delay` frames, then reflections over the next ~60 ms.
    init(delay: Int = 600, gain: Float = 0.5, distortion: Float = 0, twoSpeakers: Bool = false) {
        var lcg: UInt32 = 12345
        func rand() -> Float {
            lcg = lcg &* 1_664_525 &+ 1_013_904_223
            return Float(lcg >> 8) / Float(1 << 24)
        }
        func path(_ delay: Int, _ gain: Float) -> [(delay: Int, gain: Float)] {
            var t: [(delay: Int, gain: Float)] = [(delay, gain)]
            for i in 0..<24 {
                let d = delay + 40 + Int(rand() * 2800)
                let g = gain * 0.35 * Float(exp(-Double(i) / 8)) * (rand() < 0.5 ? -1 : 1)
                t.append((d, g))
            }
            return t
        }
        taps = path(delay, gain)
        tapsR = path(delay + 23, gain * 0.6) // the earpiece: further from the mic, quieter
        self.twoSpeakers = twoSpeakers
        self.distortion = distortion
        h.set(SC_G_CLICK_LEVEL, 0.6) // the click tests were tuned at this level (louder than the default)
        sc_set_mute_on_mic_overdub(h.engine, 1) // on the speaker: the canceller runs
        h.set(SC_G_REC_DUCK_ON, 0) // keep the playback at full level, to test the canceller alone
    }

    private func speaker(_ x: Float) -> Float { x - distortion * x * x * x }

    /// Runs `seconds`, playing `nearEnd(frame)` into the mic; returns the echo that reached the mic.
    @discardableResult
    func run(seconds: Double, chunk: Int = 256, nearEnd: (Int) -> Float = { _ in 0 }) -> [Float] {
        let total = Int(seconds * h.sampleRate)
        var mic = [Float](repeating: 0, count: chunk)
        var l = [Float](repeating: 0, count: chunk), r = [Float](repeating: 0, count: chunk)
        var echoes = [Float]()
        echoes.reserveCapacity(total)
        var done = 0
        while done < total {
            let n = min(chunk, total - done)
            for i in 0..<n {
                let t = frame + i
                var echo: Float = 0
                if twoSpeakers {
                    for tap in taps where t - tap.delay >= 0 { echo += tap.gain * speaker(outL[t - tap.delay]) }
                    for tap in tapsR where t - tap.delay >= 0 { echo += tap.gain * speaker(outR[t - tap.delay]) }
                } else {
                    for tap in taps where t - tap.delay >= 0 {
                        echo += tap.gain * speaker(0.5 * (outL[t - tap.delay] + outR[t - tap.delay]))
                    }
                }
                echoes.append(echo)
                mic[i] = echo + nearEnd(t) + (background?(t) ?? 0) + Float.random(in: -1e-4...1e-4, using: &rng)
            }
            sc_process_input(engine, mic, nil, Int32(n))
            sc_render(engine, &l, &r, Int32(n))
            outL.append(contentsOf: l[0..<n])
            outR.append(contentsOf: r[0..<n])
            frame += n
            done += n
        }
        return echoes
    }

    /// Puts a busy, music-like 2 s loop on track 0 (chord tones plus noise) and plays it.
    func playBacking(track: Int32 = 0, amp: Float = 0.3, reverb: Bool = false) {
        let frames = Int(2 * h.sampleRate)
        var lcg: UInt32 = 999
        let loop: [Float] = (0..<frames).map { i in
            lcg = lcg &* 1_664_525 &+ 1_013_904_223
            let noise = Float(lcg >> 8) / Float(1 << 23) - 1
            let t = Double(i) / h.sampleRate
            let tones = sin(2 * .pi * 330 * t) + sin(2 * .pi * 523 * t) + 0.5 * sin(2 * .pi * 784 * t)
            return amp * (0.25 * Float(tones) + 0.5 * noise)
        }
        h.dryOnly(track: track)
        if reverb { h.set(SC_P_SEND_REVERB, 0.2, track: track) } // the stereo reverb: left and right differ
        #expect(sc_paste_sample(engine, track, loop, nil, Int32(frames)) == 1)
        run(seconds: 0.05)
        h.command(SC_CMD_PLAY, track: track)
    }

    /// Records `seconds` from the mic into `track` (playing `nearEnd(frames since the recording started)` into it), after
    /// the count-in if there is one; returns the take and the echo that reached the mic meanwhile.
    func record(track: Int32, seconds: Double, nearEnd: @escaping (Int) -> Float = { _ in 0 }) -> (take: [Float], echo: [Float]) {
        h.command(SC_CMD_RECORD, track: track)
        // Wait out a count-in (if the click is on), a block at a time; the take starts within the last one.
        var last = [Float]()
        func writing() -> Bool {
            let s = sc_track_state(engine, track).status
            return s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING
        }
        repeat { last = run(seconds: 32 / h.sampleRate, chunk: 32) } while !writing()
        let into = sc_track_state(engine, track).status == SC_TRACK_RECORDING ? Int(sc_sample_frames(engine, track)) : 32
        let start = frame - into
        var echo = Array(last.suffix(into))
        echo += run(seconds: seconds - Double(into) / h.sampleRate) { nearEnd($0 - start) }
        h.command(SC_CMD_RECORD, track: track)
        run(seconds: 0.01)
        let frames = Int(sc_sample_frames(engine, track))
        var take = [Float](repeating: 0, count: frames)
        sc_copy_sample(engine, track, &take, nil, Int32(frames))
        return (take, echo)
    }
}

/// Amplitude of the `freq` component of `x` (a single-bin DFT).
func toneAmplitude(_ x: ArraySlice<Float>, freq: Double, sampleRate: Double = 48_000) -> Float {
    var re = 0.0, im = 0.0
    for (i, v) in x.enumerated() {
        let a = 2 * .pi * freq * Double(i) / sampleRate
        re += Double(v) * cos(a)
        im -= Double(v) * sin(a)
    }
    return Float(2 * sqrt(re * re + im * im) / Double(x.count))
}

func db(_ ratio: Float) -> Float { 20 * log10(max(ratio, 1e-9)) }

@Suite struct EchoCancelTests {
    /// With only the playback reaching the mic, a recording keeps almost none of it once the canceller has learnt
    /// the path.
    @Test func cancelsThePlayback() {
        let room = EchoRoom()
        room.playBacking()
        room.run(seconds: 3) // learn the path
        let reported = sc_echo_reduction_db(room.engine)
        let (take, echo) = room.record(track: 1, seconds: 1)
        let reduction = db(rms(echo) / rms(take))
        print("echo reduction: \(reduction) dB in the take, \(reported) dB reported")
        #expect(reduction > 25)
        #expect(reported > 20)
    }

    /// A note played over the loop keeps its whole decay: the tail, by then well below the playback, comes through
    /// at the same level as with nothing playing.
    @Test func keepsHeldNotesWhole() {
        let note: (Int) -> Float = { i in
            let t = Double(i) / 48_000
            return Float(0.3 * exp(-t / 0.8) * sin(2 * .pi * 440 * t))
        }
        let quiet = EchoRoom()
        let alone = quiet.record(track: 1, seconds: 3, nearEnd: note).take

        let room = EchoRoom()
        room.playBacking()
        room.run(seconds: 3)
        let (take, echo) = room.record(track: 1, seconds: 3, nearEnd: note)
        for (from, to) in [(0.2, 0.7), (1.5, 2.0), (2.4, 2.9)] {
            let a = Int(from * 48_000), b = Int(to * 48_000)
            let want = toneAmplitude(alone[a..<b], freq: 440), got = toneAmplitude(take[a..<b], freq: 440)
            print("note \(from)–\(to) s: \(db(got / want)) dB vs alone; note \(db(want / rms(echo[a..<b]))) dB vs the echo")
            #expect(abs(db(got / want)) < 1, "\(from)–\(to) s")
        }
        // Playing over the loop didn't throw the cancellation off.
        let after = room.record(track: 2, seconds: 1)
        print("echo reduction after: \(db(rms(after.echo) / rms(after.take))) dB")
        #expect(db(rms(after.echo) / rms(after.take)) > 18)
    }

    /// Strummed chords in the backing's key (sharing its pitches and harmonics, like playing along does): the
    /// canceller keeps cancelling while they ring, doesn't start over, takes nothing from them, and is still in shape
    /// after.
    @Test func keepsCancellingWhilePlayingAlong() {
        // C major, a strum every 1.5 s: harmonics land on the backing's E, C and G.
        let strum: (Int) -> Float = { i in
            let t = Double(i) / 48_000, since = t.truncatingRemainder(dividingBy: 1.5)
            var v = 0.0
            for f in [261.63, 329.63, 392.0] {
                for (h, a) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.3), (4.0, 0.15)] {
                    v += a * sin(2 * .pi * f * h * t)
                }
            }
            return Float(0.08 * exp(-since / 0.7) * v)
        }
        let quiet = EchoRoom()
        let alone = quiet.record(track: 1, seconds: 6, nearEnd: strum).take

        let room = EchoRoom()
        room.playBacking()
        room.run(seconds: 3)
        let resetsBefore = sc_echo_resets(room.engine)
        let (take, echo) = room.record(track: 1, seconds: 6, nearEnd: strum)
        let n = min(take.count, alone.count)
        let leftover = (0..<n).map { take[$0] - alone[$0] }
        let during = db(rms(echo[..<n]) / rms(leftover))
        let after = room.record(track: 2, seconds: 1)
        print("playing along: \(during) dB of echo reduction while playing, \(db(rms(after.echo) / rms(after.take))) dB after, resets \(sc_echo_resets(room.engine) - resetsBefore); playing \(db(rms(alone[..<n]) / rms(echo[..<n]))) dB vs the echo")
        #expect(sc_echo_resets(room.engine) == resetsBefore)
        #expect(during > 20)
        #expect(db(rms(after.echo) / rms(after.take)) > 20)
    }

    /// Playing on and on (never quiet for long) over a loop that holds earlier takes of the same chords, so the
    /// playback and the playing share sustained tones: the canceller never learns the playing, never starts over,
    /// and is in shape after.
    @Test func survivesLongContinuousPlaying() {
        let strum: (Int) -> Float = { i in
            let t = Double(i) / 48_000, since = t.truncatingRemainder(dividingBy: 0.5)
            var v = 0.0
            for f in [261.63, 329.63, 392.0] {
                for (h, a) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.3), (4.0, 0.15)] { v += a * sin(2 * .pi * f * h * t) }
            }
            return Float(0.3 * (0.4 + 0.6 * exp(-since / 0.4)) * v)
        }
        let room = EchoRoom()
        room.playBacking()
        room.run(seconds: 3)
        for s in 0..<6 { _ = room.record(track: Int32(1 + s % 3), seconds: 3, nearEnd: strum) } // takes join the loop
        room.run(seconds: 1.5)
        print("after 18 s of continuous playing: \(sc_echo_reduction_db(room.engine)) dB, resets \(sc_echo_resets(room.engine))")
        #expect(sc_echo_resets(room.engine) == 0)
        #expect(sc_echo_reduction_db(room.engine) > 20)
    }

    /// Recording with the playback ducked (as it is by default), playing along about as loud as the ducked echo: the
    /// canceller follows the duck, never starts over, and is in shape after.
    @Test func keepsCancellingWhileDucked() {
        let strum: (Int) -> Float = { i in
            let t = Double(i) / 48_000, since = t.truncatingRemainder(dividingBy: 0.7)
            var v = 0.0
            for f in [261.63, 329.63, 392.0, 523.25] {
                for (h, a) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.3), (4.0, 0.15)] { v += a * sin(2 * .pi * f * h * t + f) }
            }
            return Float(0.02 * exp(-since / 0.5) * v)
        }
        let room = EchoRoom()
        room.h.set(SC_G_REC_DUCK_ON, 1)
        room.h.set(SC_G_REC_DUCK, -12)
        room.playBacking(reverb: true)
        room.run(seconds: 4)
        _ = room.record(track: 1, seconds: 8, nearEnd: strum)
        let after = room.record(track: 2, seconds: 1)
        print("ducked: resets \(sc_echo_resets(room.engine)), after \(db(rms(after.echo) / rms(after.take))) dB")
        #expect(sc_echo_resets(room.engine) == 0)
        #expect(db(rms(after.echo) / rms(after.take)) > 20)
    }

    /// A distorting speaker (which a linear filter can't fully model) still gets a useful reduction.
    @Test func reducesTheEchoOfADistortingSpeaker() {
        let room = EchoRoom(distortion: 8)
        room.playBacking()
        room.run(seconds: 3)
        let (take, echo) = room.record(track: 1, seconds: 1)
        print("echo reduction with a distorting speaker: \(db(rms(echo) / rms(take))) dB")
        #expect(db(rms(echo) / rms(take)) > 15)
    }

    /// When the path changes (the phone is moved, or the audio restarts with a different latency), the canceller
    /// learns the new one.
    @Test func followsAPathChange() {
        let room = EchoRoom()
        room.playBacking()
        room.run(seconds: 3)
        room.taps = room.taps.map { ($0.delay + 150, $0.gain * 0.7) }
        room.run(seconds: 3)
        let (take, echo) = room.record(track: 1, seconds: 1)
        print("echo reduction after a path change: \(db(rms(echo) / rms(take))) dB")
        // Slower than learning from scratch: a sudden change looks like something being played at first.
        #expect(db(rms(echo) / rms(take)) > 17)
    }

    /// With two speakers playing a loop with stereo reverb, the output goes mono while cancelling, so the left/right
    /// difference doesn't reach the mic by a second path the filter can't model; it cancels as well as with one.
    @Test func cancelsTwoSpeakersByPlayingMono() {
        let room = EchoRoom(twoSpeakers: true)
        room.playBacking(reverb: true)
        room.run(seconds: 4)
        #expect(room.outL.suffix(9600) == room.outR.suffix(9600))
        let (take, echo) = room.record(track: 1, seconds: 1)
        print("echo reduction with two speakers and stereo reverb: \(db(rms(echo) / rms(take))) dB")
        #expect(db(rms(echo) / rms(take)) > 26)

        room.h.set(SC_G_REC_ECHO_CANCEL, 0) // not cancelling: stereo again
        room.run(seconds: 0.2)
        #expect(room.outL.suffix(4800) != room.outR.suffix(4800))
    }

    /// Switched off (or not on the speaker), the mic is recorded untouched.
    @Test func offLeavesTheMicAlone() {
        let room = EchoRoom()
        room.h.set(SC_G_REC_ECHO_CANCEL, 0)
        room.playBacking()
        room.run(seconds: 2)
        #expect(sc_echo_reduction_db(room.engine) == 0)
        let (take, echo) = room.record(track: 1, seconds: 1)
        #expect(abs(db(rms(echo) / rms(take))) < 1)
    }
}
