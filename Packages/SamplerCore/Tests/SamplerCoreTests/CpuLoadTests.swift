import Foundation
import SamplerCore
import Testing

/// The CPU load telemetry (sc_cpu_load, sc_note_render_time), and a benchmark of the heaviest setup the app allows.
@Suite struct CpuLoadTests {
    @Test func loadIsMeasuredAndPeakResetsOnRead() {
        let h = Harness()
        h.run(seconds: 0.5)
        let first = sc_cpu_load(h.engine)
        #expect(first.load > 0)
        #expect(first.peak >= first.load)
        #expect(first.dropouts == 0)
        #expect(sc_cpu_load(h.engine).peak == 0) // nothing rendered since the last read
    }

    @Test func skippedBuffersCountAsDropouts() {
        let h = Harness()
        var l = [Float](repeating: 0, count: 256), r = l
        func render(at time: Double) {
            sc_note_render_time(h.engine, time, 256)
            sc_render(h.engine, &l, &r, 256)
        }
        render(at: 1000)
        render(at: 1256) // follows on
        #expect(sc_cpu_load(h.engine).dropouts == 0)
        render(at: 1768) // a buffer skipped
        #expect(sc_cpu_load(h.engine).dropouts == 1)
        render(at: 0) // the audio restarted: not a dropout
        render(at: 10 * 48_000) // a jump of seconds (an interruption): not one either
        render(at: 10 * 48_000 + 256)
        #expect(sc_cpu_load(h.engine).dropouts == 1)
    }

    /// Everything at once: four tracks playing dense grain clouds through every insert (the pitch shifter with both
    /// doublers, the comb filter, the compressor keyed by another track or the clock), the EQ at 24 dB/oct, drive, all LFOs, both sends, the click, and both echo
    /// cancellers on the mic. Prints how many times faster than real time it renders and the worst buffer's load.
    /// Mostly meant to catch a change that makes rendering much costlier: a Mac is several times faster than a phone,
    /// so the numbers here are not the phone's. Meaningful in release builds: `swift test -c release --filter CpuLoad`.
    @Test func everythingOnBenchmark() {
        let h = Harness(maxSeconds: 10)
        let sr = h.sampleRate
        sc_set_mute_on_mic_overdub(h.engine, 1)
        h.set(SC_G_REC_ECHO_CANCEL, 1)
        h.set(SC_G_CLICK, SC_CLICK_ON)
        h.set(SC_G_DELAY_FEEDBACK, 0.6)
        h.set(SC_G_SHIMMER, 1)

        let frames = Int(4 * sr)
        for t: Int32 in 0..<Int32(SC_NUM_TRACKS) {
            var lcg: UInt32 = 77 &+ UInt32(t)
            let loop: [Float] = (0..<frames).map { i in
                lcg = lcg &* 1_664_525 &+ 1_013_904_223
                let x = Double(i) / sr
                return 0.2 * Float(sin(2 * .pi * (220 + 55 * Double(t)) * x)) + 0.1 * (Float(lcg >> 8) / Float(1 << 23) - 1)
            }
            #expect(sc_paste_sample(h.engine, t, loop, loop, Int32(frames)) == 1)
            h.run(seconds: 0.01)

            h.setMode(SC_MODE_GRAIN, track: t)
            let maxOf = { (p: SCParamID) in sc_param_info(p).maxValue }
            h.set(SC_P_GRAIN_DENSITY, maxOf(SC_P_GRAIN_DENSITY), track: t)
            h.set(SC_P_GRAIN_SIZE, maxOf(SC_P_GRAIN_SIZE), track: t)
            h.set(SC_P_GRAIN_SPRAY, 0.5, track: t)
            h.set(SC_P_GRAIN_SPREAD, 1, track: t)
            for mix in [SC_P_CRUSH_MIX, SC_P_RING_MIX, SC_P_PITCH_MIX, SC_P_PHASER_MIX, SC_P_CHORUS_MIX, SC_P_FILTER_MIX,
                        SC_P_COMP_MIX, SC_P_DIST_MIX] {
                h.set(mix, 1, track: t)
            }
            h.set(SC_P_CRUSH_BITS, 8, track: t)
            h.set(SC_P_CRUSH_RATE, 8000, track: t)
            h.set(SC_P_PITCH_SHIFT, 7, track: t)
            h.set(SC_P_PITCH_INTERVAL, 12, track: t)
            h.set(SC_P_PITCH_DIRECTION, SC_DOUBLER_BOTH, track: t)
            h.set(SC_P_PITCH_DOUBLE, 1, track: t)
            h.set(SC_P_PHASER_FEEDBACK, 0.7, track: t)
            h.set(SC_P_FILTER_TYPE, SC_FILTER_COMB, track: t)
            h.set(SC_P_FILTER, 0.3, track: t)
            h.set(SC_P_RESONANCE, 0.8, track: t)
            h.set(SC_P_FILTER_KEY, 3, track: t)
            h.set(SC_P_DIST_TYPE, SC_DIST_FOLD, track: t)
            h.set(SC_P_DIST_BIAS, 0.3, track: t)
            // Each track's compressor keyed by the next track (the last by the clock).
            h.set(SC_P_COMP_KEY, Float(t < 3 ? Int32(SC_COMP_KEY_TRACK1.rawValue) + t + 1 : Int32(SC_COMP_KEY_CLOCK.rawValue)), track: t)
            h.set(SC_P_EQ_ON, 1, track: t)
            h.set(SC_P_EQ_HP_FREQ, 80, track: t)
            h.set(SC_P_EQ_HP_SLOPE, 1, track: t)
            h.set(SC_P_EQ_LP_FREQ, 8000, track: t)
            h.set(SC_P_EQ_LP_SLOPE, 1, track: t)
            h.set(SC_P_EQ_B2_GAIN, 6, track: t)
            h.set(SC_P_SEND_DELAY, 0.5, track: t)
            h.set(SC_P_SEND_REVERB, 0.5, track: t)
            for slot: Int32 in 0..<Int32(SC_NUM_MODS) {
                h.set(sc_mod_param(slot, SC_MOD_DEPTH), 0.5, track: t)
                h.set(sc_mod_param(slot, SC_MOD_DEST), Float(1 + 3 * slot + t), track: t)
            }
            h.command(SC_CMD_PLAY, track: t)
        }
        // Settle (grain clouds fill up, ducks from the type changes pass), then measure.
        var lcg: UInt32 = 5
        let mic: (Int) -> Float = { _ in
            lcg = lcg &* 1_664_525 &+ 1_013_904_223
            return 0.05 * (Float(lcg >> 8) / Float(1 << 23) - 1)
        }
        h.run(seconds: 1, input: mic)
        _ = sc_cpu_load(h.engine)

        let seconds = 10.0
        let start = DispatchTime.now().uptimeNanoseconds
        let out = h.run(seconds: seconds, chunk: 256, input: mic)
        let wall = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        let load = sc_cpu_load(h.engine)
        print(String(format: "everything on: %.1fx real time (load %.1f%%, worst buffer %.1f%%)",
                     seconds / wall, load.load * 100, load.peak * 100))
        let finite = out.l.allSatisfy(\.isFinite)
        let sounding = out.l.contains { abs($0) > 0.01 } // it is all actually sounding
        #expect(finite)
        #expect(sounding)
        #if !DEBUG
        let speed = seconds / wall
        #expect(speed > 4, "rendering everything at once got much costlier")
        #endif
    }
}
