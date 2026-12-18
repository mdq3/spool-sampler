import Foundation
import SamplerCore
import Testing

/// SCTake: a take recorded in whole bars remembers the tempo and meter it was recorded at and its beats, so the app can
/// tell when the loops and the clock have drifted apart (and put them back).
@Suite struct TakeGridTests {
    let bar = 96_000 // 4/4 at 120 BPM, 48 kHz
    /// SC_P_REC_BARS values.
    let free: Float = 0, auto: Float = 1, twoBars: Float = 3

    private func take(_ h: Harness, _ track: Int32 = 0) -> SCTake { sc_track_state(h.engine, track).take }

    @Test func aTakeInWholeBarsIsOnTheGrid() {
        let h = Harness()
        h.set(SC_P_REC_BARS, twoBars)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 2)
        #expect(take(h).bpm == 0) // not until it finishes
        h.run(seconds: 2.1)
        let t = take(h)
        #expect(t.bpm == 120 && t.meter == 2 && t.beats == 8)
    }

    @Test func aFreeTakeHasNoGrid() {
        let h = Harness()
        h.set(SC_P_REC_BARS, free)
        h.set(SC_G_CLICK, SC_CLICK_REC) // counted in, but still as long as it is played
        h.command(SC_CMD_RECORD)
        h.run(seconds: 3.3)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        #expect(sc_track_state(h.engine, 0).status == SC_TRACK_PLAYING)
        #expect(take(h).bpm == 0 && take(h).beats == 0)
    }

    @Test func eighthMetersCountEighths() {
        let h = Harness()
        h.set(SC_G_METER, 8) // 6/8: six eighths a bar, 1.5 s at 120
        h.set(SC_P_REC_BARS, auto)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 3.2) // two bars and a bit
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        let t = take(h)
        #expect(t.bpm == 120 && t.meter == 8 && t.beats == 12)
        #expect(Int(sc_sample_frames(h.engine, 0)) == 2 * 72_000)
    }

    @Test func barsKeepTheirLengthWhenTheTempoMovesMidTake() {
        let h = Harness()
        h.set(SC_P_REC_BARS, auto)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1)
        h.set(SC_G_TEMPO, 90)
        h.run(seconds: 1.6) // 1.3 bars at 120
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        #expect(Int(sc_sample_frames(h.engine, 0)) == bar)
        #expect(take(h).bpm == 120 && take(h).beats == 4)
    }

    @Test func overdubsKeepItAndClearDropsIt() {
        let h = Harness()
        h.set(SC_P_REC_BARS, twoBars)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 4.1)
        h.command(SC_CMD_RECORD) // overdub
        h.run(seconds: 1)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.1)
        #expect(take(h).beats == 8)
        h.command(SC_CMD_CLEAR)
        h.run(seconds: 0.1)
        #expect(take(h).bpm == 0 && take(h).beats == 0)
    }

    @Test func aPasteTakesTheGridItIsGiven() {
        let h = Harness()
        let frames = 48_000
        let l = [Float](repeating: 0.1, count: frames)
        var given = SCTake(bpm: 97, meter: 1, beats: 3)
        #expect(sc_paste_take(h.engine, 0, l, nil, Int32(frames), &given) == 1)
        h.run(seconds: 0.05)
        #expect(take(h).bpm == 97 && take(h).meter == 1 && take(h).beats == 3)
        #expect(sc_paste_sample(h.engine, 0, l, nil, Int32(frames)) == 1) // none given: none
        h.run(seconds: 0.05)
        #expect(take(h).bpm == 0)
    }
}
