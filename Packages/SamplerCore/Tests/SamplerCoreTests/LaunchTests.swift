import Foundation
import SamplerCore
import Testing

/// SC_P_LAUNCH: PLAY and RETRIGGER wait for the next beat or bar, so a loop brought back is in step.
@Suite struct LaunchTests {
    let bar = 96_000 // 4/4 at 120 BPM, 48 kHz
    let beat = 24_000
    let beatLaunch: Float = 1, barLaunch: Float = 2

    /// Frames into the bar by the clock, and the track's head (frames into its loop).
    private func where_(_ h: Harness, _ track: Int32) -> (clock: Double, head: Double) {
        let c = sc_clock_state(h.engine), s = sc_track_state(h.engine, track)
        let clock = (Double(c.beat) + Double(c.beatPhase)) * Double(beat)
        return (clock, Double(s.playhead) * Double(sc_sample_frames(h.engine, track)))
    }

    /// Track 0 and 1: 1-bar loops, both playing in step (track 1 from 4 s), at `seconds` 4.5.
    private func twoLoops(launch: Float) -> Harness {
        let h = Harness()
        h.set(SC_P_REC_BARS, 2) // 1 bar
        h.set(SC_P_REC_BARS, 2, track: 1)
        h.command(SC_CMD_RECORD, track: 0)
        h.run(seconds: 2.5)
        h.command(SC_CMD_RECORD, track: 1) // from the downbeat at 4 s
        h.run(seconds: 4)
        h.set(SC_P_LAUNCH, launch)
        h.set(SC_P_LAUNCH, launch, track: 1)
        return h
    }

    @Test func playAfterStopWaitsForTheBarAndIsInStep() {
        let h = twoLoops(launch: barLaunch)
        h.command(SC_CMD_STOP, track: 1)
        h.run(seconds: 1.3) // 7.8 s: the tape has braked and rewound
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 0.1) // 7.9 s
        var s = sc_track_state(h.engine, 1)
        #expect(s.status == SC_TRACK_STOPPED && s.cued == 1)
        h.run(seconds: 0.5) // past the bar at 8 s
        s = sc_track_state(h.engine, 1)
        #expect(s.status == SC_TRACK_PLAYING && s.cued == 0)
        let w = where_(h, 1)
        #expect(abs(w.head - w.clock) < 2)
    }

    @Test func aPausedLoopResumesInStep() {
        let h = twoLoops(launch: barLaunch)
        h.command(SC_CMD_PLAY, track: 1) // pause, 0.25 bar in
        h.run(seconds: 1.0)
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 1.0) // the bar at 8 s
        let w = where_(h, 1)
        #expect(sc_track_state(h.engine, 1).status == SC_TRACK_PLAYING)
        #expect(abs(w.head - w.clock) < 2)
    }

    @Test func beatLaunchStartsOnTheNextBeat() {
        let h = twoLoops(launch: beatLaunch)
        h.command(SC_CMD_STOP, track: 1)
        h.run(seconds: 1.3) // 7.8 s: beat 4 started at 7.5 s
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 0.1)
        #expect(sc_track_state(h.engine, 1).cued == 1)
        h.run(seconds: 0.35) // 8.25 s: started at 8 s, from the loop start
        let w = where_(h, 1)
        #expect(abs(w.head - 12_000) < 2)
    }

    @Test func retriggerWaitsForTheBar() {
        let h = twoLoops(launch: barLaunch)
        h.run(seconds: 0.25) // 6.75 s
        h.command(SC_CMD_RETRIGGER, track: 1)
        h.run(seconds: 0.25) // 7 s: not yet
        #expect(sc_track_state(h.engine, 1).cued == 1)
        h.run(seconds: 1.25) // 8.25 s
        let w = where_(h, 1)
        #expect(sc_track_state(h.engine, 1).cued == 0)
        #expect(abs(w.head - w.clock) < 2)
    }

    @Test func playAgainCallsItOff() {
        let h = twoLoops(launch: barLaunch)
        h.command(SC_CMD_STOP, track: 1)
        h.run(seconds: 1.3)
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 0.05)
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 0.5)
        let s = sc_track_state(h.engine, 1)
        #expect(s.status == SC_TRACK_STOPPED && s.cued == 0)
    }

    @Test func offOrTheClockStoppedPlaysAtOnce() {
        let h = twoLoops(launch: 0)
        h.command(SC_CMD_STOP, track: 1)
        h.run(seconds: 1.3)
        h.command(SC_CMD_PLAY, track: 1)
        h.run(seconds: 0.05)
        #expect(sc_track_state(h.engine, 1).status == SC_TRACK_PLAYING)

        let alone = Harness()
        alone.set(SC_P_REC_BARS, 2)
        alone.command(SC_CMD_RECORD)
        alone.run(seconds: 2.5)
        alone.command(SC_CMD_STOP)
        alone.run(seconds: 1) // nothing runs: the clock stops
        alone.set(SC_P_LAUNCH, barLaunch)
        alone.command(SC_CMD_PLAY)
        alone.run(seconds: 0.05)
        #expect(sc_track_state(alone.engine, 0).status == SC_TRACK_PLAYING)
    }

    /// SYNC is each track's own: a track left Off plays at once while another waits for the bar.
    @Test func eachTrackHasItsOwnSync() {
        let h = twoLoops(launch: barLaunch)
        h.set(SC_P_LAUNCH, SC_LAUNCH_OFF) // track 0: off
        h.command(SC_CMD_STOP, track: 0) // track 1 plays on, keeping the clock going
        h.run(seconds: 1.3) // 7.8 s
        h.command(SC_CMD_PLAY, track: 0)
        h.command(SC_CMD_RETRIGGER, track: 1)
        h.run(seconds: 0.1) // 7.9 s
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(sc_track_state(h.engine, 0).cued == 0)
        #expect(sc_track_state(h.engine, 1).cued == 1) // waits for the bar at 8 s
    }
}
