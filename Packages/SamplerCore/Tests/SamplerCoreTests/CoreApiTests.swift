import Foundation
import SamplerCore
import Testing

/// Parts of the C API and params not covered elsewhere: sample-rate changes, the waveform
/// overview, chop GATE/CHANCE/ORDER, pan/drive, master and monitor, and odd render sizes.

private func allBounded(_ x: [Float], limit: Float = 1) -> Bool {
    x.allSatisfy { $0.isFinite && abs($0) <= limit }
}

@Suite struct SampleRateTests {
    @Test(arguments: [44_100.0, 96_000.0])
    func changingRateKeepsLoopsAndKeepsWorking(sr: Double) {
        let h = Harness()
        h.dryOnly()
        h.dryOnly(track: 1)
        h.recordSine(seconds: 0.5)
        h.recordSine(seconds: 0.5, track: 2)
        h.command(SC_CMD_STOP, track: 2)
        h.run(seconds: 0.1)
        #expect(h.state().status == SC_TRACK_PLAYING)

        h.setSampleRate(sr)
        #expect(sc_sample_rate(h.engine) == sr)
        // The loops are resampled: the same length in seconds, still playing (or stopped) as they were, same pitch.
        #expect(h.state(0).status == SC_TRACK_PLAYING)
        #expect(h.state(2).status == SC_TRACK_STOPPED)
        for t: Int32 in [0, 2] {
            #expect(abs(Double(sc_sample_frames(h.engine, t)) - sr / 2) < 2)
            #expect(abs(h.state(t).lengthSeconds - 0.5) < 0.001)
        }
        #expect(h.state(1).status == SC_TRACK_EMPTY)
        #expect(h.state(3).status == SC_TRACK_EMPTY)
        // Params survive the change.
        #expect(sc_get_param(h.engine, 0, SC_P_SEND_REVERB) == 0)

        let kept = h.run(seconds: 0.3)
        #expect(allBounded(kept.l) && allBounded(kept.r))
        let keptTail = Array(kept.l.suffix(Int(sr / 10)))
        #expect(rms(keptTail) > 0.05)
        #expect(power(keptTail, 440, sr) > 50 * power(keptTail, 600, sr))

        // Record → loop at the new rate: one second is one second, and the pitch is right.
        h.command(SC_CMD_STOP, track: 0)
        h.run(seconds: 0.3)
        h.recordSine(seconds: 1.0, track: 1)
        let out = h.run(seconds: 0.5)
        let st = h.state(1)
        #expect(st.status == SC_TRACK_PLAYING)
        #expect(abs(st.lengthSeconds - 1.0) < 0.01)
        #expect(abs(Double(sc_sample_frames(h.engine, 1)) - sr) < sr * 0.01)
        #expect(allBounded(out.l) && allBounded(out.r))
        #expect(rms(out.l) > 0.05)
        let tail = Array(out.l.suffix(Int(sr / 10)))
        #expect(power(tail, 440, sr) > 50 * power(tail, 600, sr))

        // Tails and the delay/reverb lines are sized for the new rate too.
        h.set(SC_P_SEND_DELAY, 1)
        h.set(SC_P_SEND_REVERB, 1)
        h.set(SC_G_SHIMMER, 1)
        let wet = h.run(seconds: 1.0)
        #expect(allBounded(wet.l) && allBounded(wet.r))
    }
}

@Suite struct CommandQueueTests {
    @Test func aFullQueueSaysSoAndFreesUpOnRender() {
        let h = Harness()
        // Nothing renders: the queue takes 255 commands, then refuses (instead of dropping them unsaid).
        var taken = 0
        for _ in 0..<300 where sc_send_command(h.engine, 0, SC_CMD_RETRIGGER) == 1 { taken += 1 }
        #expect(taken == 255)
        #expect(sc_send_command(h.engine, 7, SC_CMD_PLAY) == 0) // an invalid track
        h.run(seconds: 0.01)
        #expect(sc_send_command(h.engine, 0, SC_CMD_RETRIGGER) == 1)
    }
}

@Suite struct WaveformTests {
    @Test func emptyTrackHasNoBins() {
        let h = Harness()
        var bins = [Float](repeating: -1, count: 100)
        #expect(sc_waveform(h.engine, 0, &bins, 100) == 0)
        #expect(sc_waveform(h.engine, 7, &bins, 100) == 0) // invalid track
    }

    @Test func recordedSineGivesItsAmplitude() {
        let h = Harness()
        h.recordSine(seconds: 1.0, amp: 0.5)
        var bins = [Float](repeating: -1, count: 200)
        #expect(sc_waveform(h.engine, 0, &bins, 200) == 200)
        #expect(bins.allSatisfy { (0...1).contains($0) })
        let peak = bins.max()!
        #expect(abs(peak - 0.5) < 0.03)
        // Every bin of a steady sine is near full height (bins span ~5 cycles).
        let sorted = bins.sorted()
        #expect(sorted[sorted.count / 2] > 0.45)
    }
}

@Suite struct ChopParamTests {
    static let slices = 8
    static let sliceFrames = 6000 // 1 s loop at 48 kHz / 8 slices

    /// Records a 1 s "staircase": slice i of the tape is a 440 Hz sine at amplitude 0.08·(i+1).
    static func recordStaircase(_ h: Harness) {
        h.command(SC_CMD_RECORD)
        let start = h.frame
        h.run(seconds: 1.0) { i in
            let k = i - start
            let step = min(slices - 1, k / sliceFrames)
            return 0.08 * Float(step + 1) * Float(sin(2 * .pi * 440 * Double(k) / 48_000))
        }
        h.command(SC_CMD_RECORD)
    }

    /// RMS of frames [from, to) of each slice of `out` (slice-length units).
    static func sliceRMS(_ out: [Float], from: Double, to: Double) -> [Float] {
        (0..<(out.count / sliceFrames)).map { i in
            let a = i * sliceFrames + Int(from * Double(sliceFrames))
            let b = i * sliceFrames + Int(to * Double(sliceFrames))
            return rms(out[a..<b])
        }
    }

    /// A chop track with the staircase recorded and one loop pass already played.
    static func chopTrack(configure: (Harness) -> Void = { _ in }) -> Harness {
        let h = Harness()
        h.dryOnly()
        h.setMode(SC_MODE_CHOP)
        configure(h)
        recordStaircase(h)
        h.run(seconds: 1.0)
        return h
    }

    @Test func shorterGateLeavesSilence() {
        let full = Self.chopTrack().run(seconds: 1.0).l
        let gated = Self.chopTrack { $0.set(SC_P_GATE, 0.25) }.run(seconds: 1.0).l
        let fullLate = Self.sliceRMS(full, from: 0.5, to: 0.95)
        let gatedEarly = Self.sliceRMS(gated, from: 0.05, to: 0.2)
        let gatedLate = Self.sliceRMS(gated, from: 0.5, to: 0.95)
        for i in 0..<Self.slices {
            #expect(fullLate[i] > 0.02, "slice \(i) holds at full gate")
            #expect(gatedEarly[i] > 0.02, "slice \(i) sounds before the gate closes")
            #expect(gatedLate[i] < 1e-4, "slice \(i) is silent after the gate")
        }
    }

    @Test func chanceZeroIsSilent() {
        let h = Self.chopTrack { $0.set(SC_P_CHANCE, 0) }
        let out = h.run(seconds: 1.0)
        #expect(rms(out.l) < 1e-4)
        #expect(h.state().chopPlayhead < 0)
    }

    @Test func chanceOnePlaysEverySlice() {
        // A short gate, so a slice that doesn't trigger can't be covered by the one before.
        let h = Self.chopTrack { $0.set(SC_P_GATE, 0.5) }
        let out = h.run(seconds: 2.0).l
        let played = Self.sliceRMS(out, from: 0.05, to: 0.4)
        #expect(played.count == 2 * Self.slices)
        for (i, r) in played.enumerated() { #expect(r > 0.02, "slice \(i) played") }
    }

    @Test func halfChanceSkipsSomeSlices() {
        let h = Self.chopTrack {
            $0.set(SC_P_GATE, 0.5)
            $0.set(SC_P_CHANCE, 0.5)
        }
        let played = Self.sliceRMS(h.run(seconds: 4.0).l, from: 0.05, to: 0.4)
        let silent = played.filter { $0 < 1e-4 }.count
        let loud = played.filter { $0 > 0.02 }.count
        #expect(silent + loud == played.count) // each slice either plays or doesn't
        #expect((6...26).contains(silent), "\(silent) of 32 slices skipped")
    }

    /// Which tape slice (0..<8) sounds in each slice of two loop passes, by matching each slice's
    /// level against the forward staircase.
    static func sliceSequence(order: Int) -> [Int] {
        let reference = sliceRMS(chopTrack().run(seconds: 1.0).l, from: 0.25, to: 0.75)
        let out = chopTrack { $0.set(SC_P_ORDER, Float(order)) }.run(seconds: 2.0).l
        return sliceRMS(out, from: 0.25, to: 0.75).map { r in
            reference.indices.min { abs(reference[$0] - r) < abs(reference[$1] - r) }!
        }
    }

    @Test func forwardOrderWalksTheStaircase() {
        #expect(Self.sliceSequence(order: 0) == Array(0..<8) + Array(0..<8))
    }

    @Test func reverseOrderWalksItBackwards() {
        #expect(Self.sliceSequence(order: 1) == Array((0..<8).reversed()) + Array((0..<8).reversed()))
    }

    @Test func randomOrderDiffersFromForward() {
        let seq = Self.sliceSequence(order: 2)
        let forward = Array(0..<8) + Array(0..<8)
        #expect(seq != forward)
        #expect(Set(seq).count >= 4)
    }

    @Test func pingPongStepsOneSliceAtATime() {
        let seq = Self.sliceSequence(order: 3)
        #expect(seq != Array(0..<8) + Array(0..<8))
        for i in 1..<seq.count {
            #expect(abs(seq[i] - seq[i - 1]) == 1, "step \(i): \(seq)")
        }
        // It reaches both ends within two passes (a 14-slice cycle).
        #expect(seq.contains(0) && seq.contains(7))
    }
}

@Suite struct OutputStageTests {
    @Test(arguments: [Float(-1), 1])
    func hardPanSilencesOtherSide(pan: Float) {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        h.set(SC_P_PAN, pan)
        h.run(seconds: 0.1)
        let out = h.run(seconds: 0.5)
        let (kept, muted) = pan < 0 ? (out.l, out.r) : (out.r, out.l)
        #expect(rms(kept) > 0.1)
        #expect(rms(muted) < 1e-5)
    }

    @Test func centrePanIsBalanced() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 0.5)
        let out = h.run(seconds: 0.5)
        #expect(abs(rms(out.l) - rms(out.r)) < 1e-4)
    }

    @Test func driveAddsHarmonicsAndStaysBounded() {
        func render(drive: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 0.5)
            h.set(SC_P_DRIVE, drive)
            h.run(seconds: 0.1)
            let out = h.run(seconds: 0.5)
            #expect(allBounded(out.l) && allBounded(out.r))
            return Array(out.l.suffix(9600))
        }
        let sr = 48_000.0
        let clean = render(drive: 0), driven = render(drive: 1)
        let cleanH3 = power(clean, 1320, sr) / power(clean, 440, sr)
        let drivenH3 = power(driven, 1320, sr) / power(driven, 440, sr)
        #expect(cleanH3 < 1e-4)
        #expect(drivenH3 > 0.01) // a clipped sine's 3rd harmonic is around -10 dB
        // Drive is normalized: louder, but not by more than its tanh makeup allows.
        #expect(rms(driven) > rms(clean))
    }

    @Test func masterLevelScalesOutput() {
        func render(master: Float) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 0.5, amp: 0.2) // stays below the soft limiter's knee
            h.set(SC_G_MASTER, master)
            h.run(seconds: 0.1)
            return h.run(seconds: 0.5).l
        }
        let full = rms(render(master: 1)), half = rms(render(master: 0.5)), off = rms(render(master: 0))
        #expect(full > 0.05)
        #expect(abs(half / full - 0.25) < 0.01) // squared taper
        #expect(off < 1e-6)
    }

    @Test func monitorPassesInputThrough() {
        func render(monitor: Float) -> (l: [Float], r: [Float]) {
            let h = Harness()
            h.set(SC_G_MONITOR, monitor)
            h.set(SC_G_MASTER, 1)
            h.run(seconds: 0.1, input: h.sine(440, 0.3))
            return h.run(seconds: 0.5, input: h.sine(440, 0.3))
        }
        let off = render(monitor: 0)
        #expect(rms(off.l) < 1e-6 && rms(off.r) < 1e-6)
        let on = render(monitor: 1)
        // Unity monitor at unity master: the mono input reaches both sides at its own level.
        let inputRMS = Float(0.3 / 2.0.squareRoot())
        #expect(abs(rms(on.l) - inputRMS) < 0.01)
        #expect(abs(rms(on.r) - inputRMS) < 0.01)
        #expect(power(on.l, 440, 48_000) > 100 * power(on.l, 600, 48_000))
        // Half monitor is a quarter of the level (squared taper).
        let half = render(monitor: 0.5)
        #expect(abs(rms(half.l) / rms(on.l) - 0.25) < 0.01)
    }
}

/// The engine works in 32-frame control blocks; the host may hand it any buffer size.
@Suite struct RenderChunkTests {
    static let chunks = [1, 31, 100, 471, 1024]

    static func loopOutput(chunk: Int) -> (out: [Float], state: SCTrackState) {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0, chunk: chunk)
        let out = h.run(seconds: 1.5, chunk: chunk).l
        return (out, h.state())
    }

    @Test(arguments: chunks)
    func looperIsIndependentOfChunkSize(chunk: Int) {
        let reference = Self.loopOutput(chunk: 256).out
        let (out, st) = Self.loopOutput(chunk: chunk)
        #expect(st.status == SC_TRACK_PLAYING)
        #expect(abs(st.lengthSeconds - 1.0) < 0.01)
        #expect(out.count == reference.count)
        let maxDiff = zip(out, reference).map { abs($0 - $1) }.max() ?? 1
        #expect(maxDiff < 1e-3, "chunk \(chunk): max diff \(maxDiff)")
    }

    /// The effective LEVEL sampled every 30 ms under a free square LFO and a tape-synced sine LFO.
    static func lfoTrace(chunk: Int, sync: Bool) -> [Float] {
        let h = Harness()
        h.dryOnly()
        h.set(sc_mod_param(0, SC_MOD_SHAPE), sync ? 0 : 4)
        h.set(sc_mod_param(0, SC_MOD_SYNC), sync ? 1 : 0)
        h.set(sc_mod_param(0, SC_MOD_RATE), sync ? 0.2 : 0.6) // synced: 1 cycle per loop
        h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.8)
        h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_LEVEL))
        h.recordSine(seconds: 0.5, chunk: chunk)
        var trace: [Float] = []
        for _ in 0..<40 {
            let out = h.run(seconds: 0.03, chunk: chunk)
            #expect(allBounded(out.l) && allBounded(out.r))
            trace.append(sc_effective_param(h.engine, 0, SC_P_LEVEL))
        }
        return trace
    }

    @Test(arguments: chunks)
    func lfoIsIndependentOfChunkSize(chunk: Int) {
        for sync in [false, true] {
            let reference = Self.lfoTrace(chunk: 256, sync: sync)
            let trace = Self.lfoTrace(chunk: chunk, sync: sync)
            #expect(Set(trace.map { ($0 * 100).rounded() }).count >= 2, "LFO moves (sync \(sync))")
            // The value is read at the end of the last control block, which can lag by up to 31 frames.
            let maxDiff = zip(trace, reference).map { abs($0 - $1) }.max() ?? 1
            #expect(maxDiff < 0.01, "chunk \(chunk), sync \(sync): max diff \(maxDiff)")
        }
    }

    @Test func aFullCommandQueueRefusesUntilItIsDrained() {
        let h = Harness()
        let sent = (0..<300).map { _ in sc_send_command(h.engine, 0, SC_CMD_STOP) }
        let accepted = sent.filter { $0 == 1 }.count
        #expect(accepted >= 255 && accepted < 300) // the queue holds 256 (one slot may stay free)
        #expect(sent.suffix(300 - accepted).allSatisfy { $0 == 0 }) // refused once full, not dropped silently
        h.run(seconds: 0.01) // a render drains it
        #expect(sc_send_command(h.engine, 0, SC_CMD_STOP) == 1)
    }
}
