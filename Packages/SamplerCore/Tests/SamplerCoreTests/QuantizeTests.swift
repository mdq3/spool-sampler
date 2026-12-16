import Foundation
import SamplerCore
import Testing

/// SC_P_REC_BARS: loops a whole number of bars long, starting and ending on downbeats, so they stay in step with the
/// clock and with each other. And sc_set_io_latency: what is played in time with the output lands in time.
@Suite struct QuantizeTests {
    let bar = 96_000 // 4/4 at 120 BPM, 48 kHz
    /// SC_P_REC_BARS values.
    let free: Float = 0, auto: Float = 1, oneBar: Float = 2, twoBars: Float = 3

    private func length(_ h: Harness, _ track: Int32 = 0) -> Int { Int(sc_sample_frames(h.engine, track)) }

    /// Frames into the bar, by the clock and by a track's loop (its head, modulo a bar).
    private func inBar(_ h: Harness, _ track: Int32) -> (clock: Double, loop: Double) {
        let c = sc_clock_state(h.engine), s = sc_track_state(h.engine, track)
        let beat = Double(bar / Int(c.beatsPerBar))
        let clock = (Double(c.beat) + Double(c.beatPhase)) * beat
        let loop = (Double(s.playhead) * Double(length(h, track))).truncatingRemainder(dividingBy: Double(bar))
        return (clock, loop)
    }

    @Test func aFixedLengthStopsByItselfOnTheBar() {
        let h = Harness()
        h.set(SC_P_REC_BARS, twoBars)
        h.command(SC_CMD_RECORD) // the clock is stopped: it starts at once
        h.run(seconds: 3.9)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_RECORDING)
        #expect(sc_track_state(h.engine, 0).finishing == 0) // stopping by itself is not being told to
        h.run(seconds: 0.2)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(length(h) == 2 * bar)
    }

    @Test func loopsOfWholeBarsStayInStepWithTheClockAndEachOther() {
        let h = Harness(maxSeconds: 30)
        h.set(SC_P_REC_BARS, oneBar)
        h.command(SC_CMD_RECORD, track: 0)
        h.run(seconds: 2.7) // track 0 loops from 2 s; the clock is 0.7 s into bar 2
        h.set(SC_P_REC_BARS, twoBars, track: 1)
        h.command(SC_CMD_RECORD, track: 1) // waits for the downbeat at 4 s
        h.run(seconds: 1.5)
        #expect(sc_track_state(h.engine, 1).status == SC_TRACK_RECORDING)
        h.run(seconds: 30) // many passes
        #expect(length(h, 0) == bar && length(h, 1) == 2 * bar)
        let a = inBar(h, 0), b = inBar(h, 1)
        #expect(abs(a.loop - a.clock) < 2 && abs(b.loop - b.clock) < 2)
    }

    @Test func autoTrimsBackToTheNearestBar() {
        let h = Harness()
        h.set(SC_P_REC_BARS, auto)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 2.6) // 1.3 bars
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(length(h) == bar)
        let a = inBar(h, 0)
        #expect(abs(a.loop - a.clock) < 2) // 0.3 bars in already: in step
    }

    @Test func autoRecordsOnToTheNearestBar() {
        let h = Harness()
        h.set(SC_P_REC_BARS, auto)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 3.4) // 1.7 bars
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_RECORDING) // on to 2 bars
        #expect(sc_track_state(h.engine, 0).finishing == 1)
        h.run(seconds: 0.2)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(sc_track_state(h.engine, 0).finishing == 0)
        #expect(length(h) == 2 * bar)
        let a = inBar(h, 0)
        #expect(abs(a.loop - a.clock) < 2)
    }

    @Test func autoIsAtLeastABarAndStopStopsIt() {
        let h = Harness()
        h.set(SC_P_REC_BARS, auto)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_STOP)
        h.run(seconds: 1.6)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_STOPPED)
        #expect(length(h) == bar)
    }

    @Test func freeIsAsLongAsRecorded() {
        let h = Harness()
        h.set(SC_P_REC_BARS, free)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        #expect(length(h) == 24_000)
    }

    @Test func aLengthTheTapeCantHoldIsCutToTheBarsItCan() {
        let h = Harness(maxSeconds: 10)
        h.set(SC_P_REC_BARS, 11) // 16 bars: 32 s
        h.command(SC_CMD_RECORD)
        h.run(seconds: 11)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(length(h) == 5 * bar) // 5 bars, 10 s
    }

    @Test func withTheClockRunningItWaitsForTheDownbeat() {
        let h = Harness() // the click off (no count-in); a loop on track 1 keeps the clock going from 0
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.7)
        h.command(SC_CMD_RECORD, track: 1)
        h.run(seconds: 0.05)
        h.set(SC_P_REC_BARS, oneBar)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_EMPTY) // still 0.25 s to the downbeat at 2 s
        h.run(seconds: 0.5)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_RECORDING)
    }

    /// An impulse in the input: one frame of 1 at `at`.
    private func impulse(at: Int) -> (Int) -> Float { { $0 == at ? 1 : 0 } }

    @Test func aTakeIsShiftedBackByTheRoundTrip() {
        let h = Harness()
        sc_set_io_latency(h.engine, 480)
        h.set(SC_P_REC_BARS, oneBar)
        h.command(SC_CMD_RECORD) // starts on frame 0
        // Played on beat 2 (heard at 24000): it comes in 480 frames later. And one played 200 frames before the take
        // started: that belongs at the loop's end.
        h.run(seconds: 2.1) { $0 == 24_480 || $0 == 280 ? 1 : 0 }
        var l = [Float](repeating: 0, count: bar)
        sc_copy_sample(h.engine, 0, &l, nil, Int32(bar))
        let hits = l.indices.filter { l[$0] > 0.5 }
        #expect(hits == [24_000, bar - 200])
    }

    @Test func anOverdubIsShiftedBackByTheRoundTrip() {
        let h = Harness()
        h.set(SC_P_DUB_FEEDBACK, 1)
        h.set(SC_P_REC_BARS, oneBar)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 2.1) // a silent bar, looping from 2 s (frame 96000)
        sc_set_io_latency(h.engine, 480)
        h.command(SC_CMD_RECORD) // overdub
        // Played as the loop's frame 12000 was heard (frame 96000 + 96000 + 12000 out): it comes in 480 later.
        h.run(seconds: 2.5) { $0 == 2 * 96_000 + 12_000 + 480 ? 1 : 0 }
        var l = [Float](repeating: 0, count: bar)
        sc_copy_sample(h.engine, 0, &l, nil, Int32(bar))
        let hits = l.indices.filter { l[$0] > 0.5 }
        #expect(hits == [12_000])
    }
}
