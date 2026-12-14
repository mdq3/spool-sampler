import Foundation
import SamplerCore
import Testing

/// SC_G_COUNT_IN: RECORD on an empty track with the click on arms it, and it starts recording exactly on a downbeat.
@Suite struct CountInTests {
    let bar = 96_000 // 4/4 at 120 BPM, 48 kHz

    /// Frames recorded on track 0 after rendering `seconds` from the RECORD command.
    private func recorded(_ h: Harness, seconds: Double) -> Int {
        h.command(SC_CMD_RECORD)
        h.run(seconds: seconds)
        return Int(sc_sample_frames(h.engine, 0))
    }

    @Test func oneBarBeforeTheTakeWithTheClockStopped() {
        let h = Harness()
        h.set(SC_G_CLICK, 1)
        h.command(SC_CMD_RECORD)
        let out = h.run(seconds: 1) // half the count-in
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_EMPTY)
        #expect(sc_track_state(h.engine, 0).countIn == 2) // beats 3 and 4 to come
        #expect(out.l.contains { abs($0) > 0.01 }) // the count-in clicks
        h.run(seconds: 1.5)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_RECORDING)
        #expect(sc_track_state(h.engine, 0).countIn == 0)
        #expect(Int(sc_sample_frames(h.engine, 0)) == 120_000 - bar) // started on frame 96000
    }

    @Test func withTheClockRunningItCountsTheRestOfTheBarThenWholeBars() {
        let h = Harness()
        h.set(SC_G_CLICK, 2) // the clock runs from the start
        h.run(seconds: 1.75) // 84000 frames: into beat 4
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5) // past the next downbeat: a whole bar still to go
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_EMPTY)
        #expect(sc_track_state(h.engine, 0).countIn == 4) // on beat 1 of the count-in bar
        h.run(seconds: 2)
        #expect(Int(sc_sample_frames(h.engine, 0)) == 84_000 + 120_000 - 2 * bar) // started on frame 192000
    }

    @Test func recordAgainCancelsIt() {
        let h = Harness()
        h.set(SC_G_CLICK, 1)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 3)
        let s = sc_track_state(h.engine, 0)
        #expect(s.status == SC_TRACK_EMPTY && s.countIn == 0)
        #expect(sc_clock_state(h.engine).running == 0)
    }

    @Test func noCountInWithTheClickOffOrTheCountInOff() {
        let off = Harness() // the click is off by default
        #expect(recorded(off, seconds: 0.5) == 24_000)
        let none = Harness()
        none.set(SC_G_CLICK, 1)
        none.set(SC_G_COUNT_IN, 0)
        #expect(recorded(none, seconds: 0.5) == 24_000)
    }

    @Test func anOverdubIsCountedInToo() {
        let h = Harness()
        h.set(SC_G_CLICK, 1)
        h.set(SC_G_COUNT_IN, 0)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.3)
        h.command(SC_CMD_RECORD) // looping (the clock runs on: 62400 frames in, into beat 3)
        h.run(seconds: 0.1)
        h.set(SC_G_COUNT_IN, 1)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.25) // 1.65 s in
        var s = sc_track_state(h.engine, 0)
        #expect(s.status == SC_TRACK_PLAYING && s.countIn == 5) // beat 4 of bar 1, then the whole of bar 2
        h.run(seconds: 2)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        h.run(seconds: 0.4) // past the downbeat at 4 s
        s = sc_track_state(h.engine, 0)
        #expect(s.status == SC_TRACK_OVERDUBBING && s.countIn == 0)
    }

    @Test func aStoppedLoopStartsWithItsOverdub() {
        let h = Harness()
        h.set(SC_G_COUNT_IN, 0)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_STOP) // the clock stops with it
        h.run(seconds: 0.1)
        h.set(SC_G_CLICK, 1)
        h.set(SC_G_COUNT_IN, 1)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.5)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_STOPPED) // still counting in
        h.run(seconds: 0.6)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_OVERDUBBING)
    }

    /// An overdub from stopped starts the tape at full speed: what is played at its start lands on the tape as it was
    /// played, not squeezed by the tape spinning up (BRAKE) into a burst.
    @Test func anOverdubFromStoppedIsNotSqueezed() {
        let h = Harness()
        h.set(SC_G_CLICK, 1)
        h.set(SC_G_COUNT_IN, 0)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 2) // a 2 s loop of silence
        h.command(SC_CMD_STOP)
        h.run(seconds: 1)
        h.set(SC_G_COUNT_IN, 1)
        h.command(SC_CMD_RECORD)
        let tone: (Int) -> Float = { 0.1 * Float(sin(2 * .pi * 440 * Double($0) / 48_000)) }
        h.run(seconds: 3, input: tone) // a bar of count-in, then a second of overdub
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.05)
        var l = [Float](repeating: 0, count: 96_000)
        sc_copy_sample(h.engine, 0, &l, nil, 96_000)
        let start = l[480..<12_000] // the first quarter second, after the dub's 10 ms fade-in
        #expect(start.map(abs).max()! < 0.11)
        #expect(abs(toneAmplitude(start, freq: 440) - 0.1) < 0.01)
    }
}
