import Foundation
import SamplerCore
import Testing

@Suite struct LooperTests {
    @Test func recordThenLoopPlaysBack() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        let out = h.run(seconds: 0.5)
        let st = h.state()
        #expect(st.status == SC_TRACK_PLAYING)
        #expect(abs(st.lengthSeconds - 1.0) < 0.01)
        #expect(rms(out.l) > 0.05)
    }

    @Test func scopeFollowsTrackOutput() {
        let h = Harness()
        h.dryOnly()
        let n = Int(SC_SCOPE_SAMPLES)
        var buf = [Float](repeating: 0, count: n)
        #expect(sc_scope(h.engine, 0, &buf, 100_000) == SC_SCOPE_SAMPLES)
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.5)
        sc_scope(h.engine, 0, &buf, SC_SCOPE_SAMPLES)
        // Raw samples, not an envelope: the 440 Hz sine crosses zero upward ~19 times in 2048 samples.
        let rising = (1..<n).filter { buf[$0 - 1] <= 0 && buf[$0] > 0 }.count
        #expect((17...21).contains(rising))
        #expect(rms(buf) > 0.05)
        // Other tracks stay flat.
        sc_scope(h.engine, 1, &buf, SC_SCOPE_SAMPLES)
        #expect(buf.allSatisfy { $0 == 0 })
        h.command(SC_CMD_CLEAR)
        h.run(seconds: 0.3)
        sc_scope(h.engine, 0, &buf, SC_SCOPE_SAMPLES)
        #expect(rms(buf) < 1e-4)
    }

    /// The tape's edit count moves with every change to the tape (a take, an overdub, a clear, a paste) and holds
    /// while the tape only plays, so the app can tell unsaved tapes without copying them.
    @Test func tapeEditsCountChangesToTheTape() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.05)
        let afterTake = h.state().tapeEdits
        h.run(seconds: 0.5) // playing
        #expect(h.state().tapeEdits == afterTake)
        h.command(SC_CMD_RECORD) // overdub
        h.run(seconds: 0.2)
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.05)
        let afterDub = h.state().tapeEdits
        #expect(afterDub != afterTake)
        h.run(seconds: 0.3)
        #expect(h.state().tapeEdits == afterDub)
        h.command(SC_CMD_CLEAR)
        h.run(seconds: 0.05)
        #expect(h.state().tapeEdits != afterDub)
        let afterClear = h.state().tapeEdits
        let l = [Float](repeating: 0.1, count: 48_000)
        #expect(sc_paste_sample(h.engine, 0, l, nil, Int32(l.count)) == 1)
        h.run(seconds: 0.05)
        #expect(h.state().tapeEdits != afterClear)
    }

    @Test func clearSilencesTrack() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.2)
        h.command(SC_CMD_CLEAR)
        let out = h.run(seconds: 0.2)
        #expect(h.state().status == SC_TRACK_EMPTY)
        #expect(rms(out.l.suffix(4800)) < 1e-4)
    }

    @Test func copyPasteMovesSampleBetweenTracks() {
        let h = Harness()
        h.dryOnly(track: 1)
        h.recordSine(seconds: 1)
        h.run(seconds: 0.05)
        let frames = Int(sc_sample_frames(h.engine, 0))
        #expect(frames > 40_000)
        var l = [Float](repeating: 0, count: frames), r = l
        #expect(Int(sc_copy_sample(h.engine, 0, &l, &r, Int32(frames))) == frames)

        #expect(sc_paste_sample(h.engine, 1, l, r, Int32(frames)) == 1)
        #expect(sc_paste_pending(h.engine) == 1)
        #expect(sc_paste_sample(h.engine, 2, l, r, Int32(frames)) == 0) // one at a time
        h.run(seconds: 0.01)
        #expect(sc_paste_pending(h.engine) == 0)
        #expect(h.state(1).status == SC_TRACK_STOPPED)
        #expect(Int(sc_sample_frames(h.engine, 1)) == frames)
        var l2 = [Float](repeating: 0, count: frames), r2 = l2
        sc_copy_sample(h.engine, 1, &l2, &r2, Int32(frames))
        #expect(l2 == l && r2 == r)

        // Muting track 0 leaves only the pasted copy, which plays once started.
        h.set(SC_P_LEVEL, 0, track: 0)
        h.command(SC_CMD_PLAY, track: 1)
        let out = h.run(seconds: 0.5)
        #expect(rms(out.l.suffix(12_000)) > 0.1)

        // A second paste replaces the tape again (the staging buffer came back from the swap).
        let short = [Float](repeating: 0.25, count: 4800)
        #expect(sc_paste_sample(h.engine, 1, short, nil, 4800) == 1)
        h.run(seconds: 0.01)
        #expect(sc_sample_frames(h.engine, 1) == 4800)
        var back = [Float](repeating: 0, count: 4800)
        sc_copy_sample(h.engine, 1, &back, nil, 4800)
        #expect(back == short)
        // Track 0 kept its own tape.
        #expect(Int(sc_sample_frames(h.engine, 0)) == frames)
    }

    @Test func pastedTapeStartsFromStartCaliper() {
        // Restoring a project sets the calipers, then loads the tape: the first PLAY must start
        // from START, not from the beginning of the recording.
        let h = Harness()
        let frames = 48_000
        let ramp = (0..<frames).map { Float($0) / Float(frames) }
        h.set(SC_P_START, 0.5)
        h.run(seconds: 0.01) // audio already running: the calipers are current when the tape lands
        #expect(sc_paste_sample(h.engine, 0, ramp, nil, Int32(frames)) == 1)
        h.run(seconds: 0.01)
        #expect(abs(h.state().playhead - 0.5) < 0.01)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.01)
        let p = h.state().playhead
        #expect(p >= 0.5 && p < 0.53)
    }

    @Test(arguments: [0, 2]) // bars 0: closed by RECORD; 2: in whole bars, finishing on the bar line by itself
    func newTakeLoopsBetweenCalipersSetBeforeIt(bars: Int) {
        // Calipers left from an earlier take (CLEAR keeps the params): the new take plays inside them from the start.
        let h = Harness()
        h.set(SC_P_START, 0.5)
        h.set(SC_P_END, 0.75)
        h.set(SC_P_REC_BARS, Float(bars))
        h.command(SC_CMD_RECORD)
        h.run(seconds: bars == 0 ? 1.0 : 6.0, input: h.sine(440, 0.5))
        if bars == 0 { h.command(SC_CMD_RECORD) }
        h.run(seconds: 0.01)
        #expect(h.state().status == SC_TRACK_PLAYING)
        for _ in 0..<30 {
            h.run(seconds: 0.02)
            let ph = h.state().playhead
            #expect(ph >= 0.499 && ph <= 0.751)
        }
    }

    @Test func pasteClipsToCapacityAndIgnoresTinySamples() {
        let h = Harness(maxSeconds: 1)
        let cap = Int(sc_sample_capacity(h.engine))
        let big = [Float](repeating: 0.1, count: cap + 1000)
        #expect(sc_paste_sample(h.engine, 0, big, nil, Int32(big.count)) == 1)
        h.run(seconds: 0.01)
        #expect(Int(sc_sample_frames(h.engine, 0)) == cap)
        #expect(sc_paste_sample(h.engine, 0, big, nil, 10) == 1)
        h.run(seconds: 0.01)
        #expect(h.state(0).status == SC_TRACK_EMPTY)
    }

    @Test func overdubAddsMaterial() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_DUB_FEEDBACK, 1.0)
        h.recordSine(seconds: 0.5, amp: 0.1)
        let before = rms(h.run(seconds: 0.5).l)
        h.command(SC_CMD_RECORD) // overdub
        h.run(seconds: 0.5, input: h.sine(220, 0.3))
        #expect(h.state().status == SC_TRACK_OVERDUBBING)
        h.command(SC_CMD_RECORD) // back to play
        let after = rms(h.run(seconds: 0.5).l)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(after > before * 1.8)
    }

    @Test func stopFadesOutAndPlayResumes() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_BRAKE, 0)
        h.recordSine(seconds: 0.5)
        h.run(seconds: 0.1)
        h.command(SC_CMD_PLAY)
        let stopped = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(rms(stopped.l.suffix(2400)) < 1e-4)
        h.command(SC_CMD_PLAY)
        let resumed = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(rms(resumed.l) > 0.05)
    }

    @Test func pauseKeepsPositionStopRewinds() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.4)
        h.command(SC_CMD_PLAY) // pause: brakes, stays where it stopped
        h.run(seconds: 0.5)
        let paused = h.state().playhead
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 1)
        #expect(paused > 0.3)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.4)
        #expect(h.state().status == SC_TRACK_PLAYING)
        #expect(h.state().paused == 0)
        h.command(SC_CMD_STOP) // stop: brakes, then returns to the loop start
        h.run(seconds: 0.02)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead > 0.5) // still braking
        h.run(seconds: 0.5)
        #expect(h.state().playhead < 1e-3)
        let silent = h.run(seconds: 0.1)
        #expect(rms(silent.l) < 1e-4)
        h.command(SC_CMD_PLAY)
        let out = h.run(seconds: 0.1)
        #expect(rms(out.l) > 0.05)
        let ph = h.state().playhead // from the start, ramping up through the brake
        #expect(ph > 0.005 && ph < 0.1)
    }

    @Test func stopWhilePausedClearsPause() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.run(seconds: 0.4)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.5)
        #expect(h.state().paused == 1)
        h.command(SC_CMD_STOP)
        h.run(seconds: 0.05)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead < 1e-3)
    }

    @Test func stopWhileRecordingLeavesLoopStopped() {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 0.5)
        h.command(SC_CMD_STOP)
        let out = h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_STOPPED)
        #expect(h.state().paused == 0)
        #expect(h.state().playhead < 1e-3)
        #expect(rms(out.l) < 1e-4)
    }

    @Test func reverseSpeedStillPlays() {
        let h = Harness()
        h.dryOnly()
        h.set(SC_P_SPEED, -1)
        h.set(SC_P_END, 0.3)
        h.recordSine(seconds: 1.0)
        let out = h.run(seconds: 1.0)
        #expect(rms(out.l) > 0.05)
        #expect(out.l.allSatisfy { $0.isFinite })
    }

    @Test(arguments: [Float(1), -1])
    func playheadStaysBetweenCalipers(speed: Float) {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SPEED, speed)
        h.command(SC_CMD_RETRIGGER)
        h.run(seconds: 0.05)
        #expect(abs(h.state().loopStart - 0.25) < 1e-3)
        #expect(abs(h.state().loopLength - 0.25) < 1e-3)
        for _ in 0..<40 {
            h.run(seconds: 0.02)
            let ph = h.state().playhead
            #expect(ph >= 0.249 && ph <= 0.501)
        }
    }

    @Test func scrubFollowsFingerOutsideWindow() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SCRUB, 1)
        h.run(seconds: 0.05)
        // Touch outside the window: the head jumps there, and holding still is silent.
        sc_scrub(h.engine, 0, 1, 0.8, 0)
        h.run(seconds: 0.05)
        #expect(abs(h.state().playhead - 0.8) < 0.01)
        #expect(rms(h.run(seconds: 0.05).l) < 0.01)
        // Dragging sounds and the head follows.
        var moving = [Float]()
        for k in 1...20 {
            sc_scrub(h.engine, 0, 1, 0.8 - Float(k) * 0.005, 0)
            moving += h.run(seconds: 0.01).l
        }
        #expect(rms(moving) > 0.05)
        h.run(seconds: 0.2)
        #expect(abs(h.state().playhead - 0.7) < 0.01)
        // Release: the tape carries on and snaps back into the loop window.
        sc_scrub(h.engine, 0, 0, 0.7, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
    }

    @Test func scrubSoundsWhileStopped() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY)
        h.run(seconds: 0.3)
        #expect(h.state().status == SC_TRACK_STOPPED)
        var out = [Float]()
        for k in 0..<20 {
            sc_scrub(h.engine, 0, 1, 0.2 + Float(k) * 0.01, 0)
            out += h.run(seconds: 0.01).l
        }
        #expect(rms(out) > 0.05)
        sc_scrub(h.engine, 0, 0, 0.4, 0)
        h.run(seconds: 0.05)
        #expect(rms(h.run(seconds: 0.05).l) < 0.001)
    }

    /// Drags the finger at 1x tape speed with uneven touch events (~60 Hz) and measures how steady
    /// the pitch is: the spread of zero-crossing periods of the scrubbed 440 Hz sine, relative.
    func scrubPitchJitter(sendVelocity: Bool, velocityError: Float = 0) -> Double {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 2.0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY) // stopped: only the hand moves the tape
        h.run(seconds: 0.3)
        let v: Float = 0.5 // recordings per second = 1x on a 2 s recording
        var t = 0.0
        var out = [Float]()
        var k = 0
        while t < 1.0 {
            let err = k % 2 == 0 ? velocityError : -velocityError // a noisy velocity estimate
            sc_scrub(h.engine, 0, 1, 0.1 + v * Float(t), sendVelocity ? v * (1 + err) : 0)
            let frames = k % 3 == 0 ? 1000 : 700 // uneven delivery, ~60 Hz average
            out += h.run(seconds: (Double(frames) + 0.5) / h.sampleRate).l
            t += Double(frames) / h.sampleRate
            k += 1
        }
        // Zero-crossing periods after the glide settled.
        var periods = [Double]()
        var last: Double?
        let start = Int(0.2 * h.sampleRate)
        for i in start..<(out.count - 1) where out[i] <= 0 && out[i + 1] > 0 {
            let x = Double(i) + Double(-out[i] / (out[i + 1] - out[i]))
            if let l = last { periods.append(x - l) }
            last = x
        }
        let mean = periods.reduce(0, +) / Double(periods.count)
        let sd = sqrt(periods.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(periods.count))
        #expect(abs(mean - h.sampleRate / 440) < 2) // about 1x
        return sd / mean
    }

    @Test func scrubPitchIsSteady() {
        let withVelocity = scrubPitchJitter(sendVelocity: true)
        let noisyVelocity = scrubPitchJitter(sendVelocity: true, velocityError: 0.15)
        let positionsOnly = scrubPitchJitter(sendVelocity: false)
        print("scrub pitch jitter: velocity \(withVelocity), noisy velocity \(noisyVelocity), positions only \(positionsOnly)")
        // Chasing positions alone (the first version) measured ~22% here.
        #expect(withVelocity < 0.002)
        #expect(noisyVelocity < 0.015)
        #expect(positionsOnly < 0.02)
    }

    @Test func scrubIgnoredWhenOff() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.run(seconds: 0.05)
        sc_scrub(h.engine, 0, 1, 0.9, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
    }

    @Test func scrubInChopPlaysTapeUnderFinger() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_CHOP)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_SCRUB, 1)
        h.run(seconds: 0.1)
        var out = [Float]()
        for k in 0..<20 {
            sc_scrub(h.engine, 0, 1, 0.7 + Float(k) * 0.005, 0)
            out += h.run(seconds: 0.01).l
        }
        #expect(rms(out) > 0.05)
        #expect(h.state().playhead > 0.6) // beyond the right caliper
        sc_scrub(h.engine, 0, 0, 0.8, 0)
        h.run(seconds: 0.05)
        let ph = h.state().playhead
        #expect(ph >= 0.249 && ph <= 0.501)
        #expect(rms(h.run(seconds: 0.2).l) > 0.05) // slice triggers resume
    }

    @Test func scrubInGrainSpawnsAtFinger() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_START, 0.25)
        h.set(SC_P_END, 0.5)
        h.set(SC_P_GRAIN_SPRAY, 0)
        h.set(SC_P_SCRUB, 1)
        h.command(SC_CMD_PLAY) // stopped: the held finger still sounds
        h.run(seconds: 0.3)
        sc_scrub(h.engine, 0, 1, 0.8, 0)
        h.run(seconds: 0.2)
        #expect(rms(h.run(seconds: 0.2).l) > 0.02)
        #expect(abs(h.state().grainCenter - 0.8) < 0.01)
        var pos = [Float](repeating: 0, count: Int(SC_MAX_GRAINS))
        let n = Int(sc_grain_positions(h.engine, 0, &pos, SC_MAX_GRAINS))
        #expect(n > 0)
        // Grains spawn at 0.8 and drift at most one grain length (120 ms of a 1 s loop).
        #expect(pos.prefix(n).allSatisfy { $0 >= 0.79 && $0 <= 0.93 })
    }

    @Test func crossedCalipersAreOrdered() {
        let h = Harness()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_START, 0.8)
        h.set(SC_P_END, 0.6)
        h.run(seconds: 0.01)
        #expect(abs(h.state().loopStart - 0.6) < 1e-3)
        #expect(abs(h.state().loopLength - 0.2) < 1e-3)
    }
}
