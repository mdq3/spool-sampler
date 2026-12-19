import Foundation
import SamplerCore

/// Raw engine pointer captured by real-time render blocks.
struct RealtimeHandle: @unchecked Sendable {
    let raw: OpaquePointer
}

/// A track's tape on the clipboard.
struct SampleClip: Sendable, Equatable {
    let left: [Float]
    let right: [Float]
    /// The take's place on the tempo grid, if it has one (it goes back with the tape on a paste).
    var grid: TakeGrid? = nil
}

/// Main-thread wrapper around the C API of the DSP core.
@MainActor
final class CoreEngine {
    static let trackCount = Int(SC_NUM_TRACKS)
    static let trackParamCount = Int(SC_TRACK_PARAM_COUNT.rawValue)
    static let paramCount = Int(SC_PARAM_COUNT.rawValue)

    let handle: OpaquePointer
    /// Set once the handle went to the audio graph's render blocks (see `deinit`).
    private var handedToAudio = false

    /// The handle for real-time render blocks. Once taken, the core is never destroyed: a render callback may still
    /// be running while the app tears down.
    var realtimeHandle: RealtimeHandle {
        handedToAudio = true
        return RealtimeHandle(raw: handle)
    }

    init(sampleRate: Double = 48_000, maxSeconds: Double = 30) {
        handle = sc_create(sampleRate, maxSeconds)!
    }

    /// Frees the core (its tapes are tens of MB) unless audio ever rendered from it: a model made offline (tests,
    /// previews) gives it back; the app's lives as long as the app.
    isolated deinit {
        if !handedToAudio { sc_destroy(handle) }
    }

    var sampleRate: Double { sc_sample_rate(handle) }

    /// Reallocates buffers, resampling the loops (a recording in progress is lost). Only call while audio is stopped.
    func setSampleRate(_ rate: Double) { sc_set_sample_rate(handle, rate) }

    @discardableResult
    func set(_ param: SCParamID, _ value: Float, track: Int) -> Float {
        sc_set_param(handle, Int32(track), param, value)
    }

    func get(_ param: SCParamID, track: Int) -> Float {
        sc_get_param(handle, Int32(track), param)
    }

    /// Queues the command for the next render; false if it wasn't (the queue is full: nothing is rendering).
    @discardableResult
    func send(_ command: SCCommand, track: Int) -> Bool {
        sc_send_command(handle, Int32(track), command) != 0
    }

    /// Scrub: `position` is 0...1 of the whole recording, `velocity` in recordings per second.
    func scrub(track: Int, active: Bool, position: Float, velocity: Float = 0) {
        sc_scrub(handle, Int32(track), active ? 1 : 0, position, velocity)
    }

    func state(track: Int) -> SCTrackState {
        sc_track_state(handle, Int32(track))
    }

    func effectiveParams(track: Int) -> [Float] {
        var out = [Float](repeating: 0, count: Self.trackParamCount)
        sc_effective_params(handle, Int32(track), &out, Int32(out.count))
        return out
    }

    func waveform(track: Int, bins: Int) -> [Float] {
        var out = [Float](repeating: 0, count: bins)
        let n = Int(sc_waveform(handle, Int32(track), &out, Int32(bins)))
        return n == 0 ? [] : out
    }

    /// Grains the track started since `seen` (see sc_grain_spawns), oldest first; moves `seen` on to now.
    /// With `catchUp`, only moves `seen` on.
    func grainSpawns(track: Int, seen: inout UInt32, catchUp: Bool = false) -> [SCGrainSpawn] {
        if catchUp {
            sc_grain_spawns(handle, Int32(track), &seen, nil, 0)
            return []
        }
        var out = [SCGrainSpawn](repeating: SCGrainSpawn(), count: Int(SC_GRAIN_HISTORY))
        let n = Int(sc_grain_spawns(handle, Int32(track), &seen, &out, SC_GRAIN_HISTORY))
        return Array(out.prefix(n))
    }

    var masterPeak: Float { sc_master_peak(handle) }

    /// Render load (see sc_cpu_load). Reading it resets the peak, so only `AppModel.tick()` reads it.
    func cpuLoad() -> SCCpuLoad { sc_cpu_load(handle) }

    var clockState: SCClockState { sc_clock_state(handle) }

    /// A copy of the track's tape (nil when empty).
    func copySample(track: Int) -> SampleClip? {
        let n = Int(sc_sample_frames(handle, Int32(track)))
        guard n > 0 else { return nil }
        var l = [Float](repeating: 0, count: n), r = l
        let got = Int(sc_copy_sample(handle, Int32(track), &l, &r, Int32(n)))
        guard got > 0 else { return nil }
        return SampleClip(left: Array(l.prefix(got)), right: Array(r.prefix(got)),
                          grid: TakeGrid(state(track: track).take))
    }

    /// Replaces the track's tape, and its grid with the clip's (applied at the next render). False if a paste is
    /// still pending.
    func pasteSample(_ clip: SampleClip, track: Int) -> Bool {
        var take = clip.grid?.core ?? SCTake()
        return sc_paste_take(handle, Int32(track), clip.left, clip.right, Int32(clip.left.count), &take) != 0
    }

    var pastePending: Bool { sc_paste_pending(handle) != 0 }

    /// Mute the output while a track records or overdubs from the mic (when the mic can hear the speaker).
    func setMuteOnMicOverdub(_ on: Bool) { sc_set_mute_on_mic_overdub(handle, on ? 1 : 0) }
    func setIoLatency(frames: Int) { sc_set_io_latency(handle, Int32(clamping: frames)) }

    /// True while that mute is in effect.
    var outputMuted: Bool { sc_output_muted(handle) != 0 }

    // Echo canceller diagnostics (see sampler_core.h).
    var echoReductionDb: Float { sc_echo_reduction_db(handle) }
    var echoResets: Int { Int(sc_echo_resets(handle)) }
    var echoFilterUpdates: Int { Int(sc_echo_filter_updates(handle)) }
    func echoStats() -> [Float] {
        var s = [Float](repeating: 0, count: 12)
        let n = Int(sc_echo_stats(handle, &s, Int32(s.count)))
        return Array(s.prefix(n))
    }
    func clickCancelStats() -> [Float] {
        var s = [Float](repeating: 0, count: 8)
        let n = Int(sc_click_cancel_stats(handle, &s, Int32(s.count)))
        return Array(s.prefix(n))
    }
    func echoPathProfile() -> [Float] {
        var e = [Float](repeating: 0, count: 512)
        let n = Int(sc_echo_path_profile(handle, &e, Int32(e.count)))
        return Array(e.prefix(n))
    }

    /// The track's latest output samples (mono), oldest first.
    func eqResponse(track: Int, hz: [Float]) -> [Float] {
        var db = [Float](repeating: 0, count: hz.count)
        sc_eq_response(handle, Int32(track), hz, &db, Int32(hz.count))
        return db
    }

    /// The curve of an EQ set by `params` (a track's values), whole (stage -1) or one stage alone, in dB at `hz`.
    func eqCurve(params: [Float], stage: Int, hz: [Float]) -> [Float] {
        var db = [Float](repeating: 0, count: hz.count)
        sc_eq_curve(params, sampleRate, Int32(stage), hz, &db, Int32(hz.count))
        return db
    }

    /// The signal into and out of the track's EQ, the last SC_SCOPE_SAMPLES samples of each.
    func eqScope(track: Int) -> (pre: [Float], post: [Float]) {
        var pre = [Float](repeating: 0, count: Int(SC_SCOPE_SAMPLES)), post = pre
        sc_eq_scope(handle, Int32(track), &pre, &post, Int32(pre.count))
        return (pre, post)
    }

    /// The reverb's return going into the master, the last SC_SCOPE_SAMPLES samples.
    func reverbScope() -> [Float] {
        var out = [Float](repeating: 0, count: Int(SC_SCOPE_SAMPLES))
        sc_reverb_scope(handle, &out, Int32(out.count))
        return out
    }

    func scope(track: Int) -> [Float] {
        var out = [Float](repeating: 0, count: Int(SC_SCOPE_SAMPLES))
        sc_scope(handle, Int32(track), &out, Int32(out.count))
        return out
    }
}
