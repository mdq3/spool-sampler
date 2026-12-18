import Foundation
import SamplerCore

/// The clock's bar and beat lengths, and the transport: commands, PLAY / PAUSE / STOP over every track, the
/// selected track's mode.
extension AppModel {
    /// While a track records in whole bars (its SC_P_REC_BARS not Free): "BAR 2/4" with a fixed length, else "BAR 2".
    /// Nil in Free.
    func recordingBars(_ st: SCTrackState) -> String? {
        let setting = Int32(value(SC_P_REC_BARS).rounded())
        guard setting > 0, st.status == SC_TRACK_RECORDING else { return nil }
        let barSeconds = beatSeconds * Double(beatsPerBar)
        let current = Int(Double(st.lengthSeconds) / barSeconds) + 1
        let fixed = Int(sc_rec_bars_count(setting))
        return fixed > 0 ? "BAR \(min(current, fixed))/\(fixed)" : "BAR \(current)"
    }

    /// One beat (click) at the current tempo and meter, in seconds: x/8 meters count eighths.
    var beatSeconds: Double {
        let meter = Int32(value(SC_G_METER).rounded())
        return 60 / Double(max(1, value(SC_G_TEMPO))) * (sc_meter_unit(meter) == 8 ? 0.5 : 1)
    }

    /// Beats in a bar (the meter's top number).
    var beatsPerBar: Int { Int(sc_meter_beats(Int32(value(SC_G_METER).rounded()))) }

    /// The time signature as written: "4/4", "6/8".
    var meterText: String {
        let meter = Int32(value(SC_G_METER).rounded())
        return "\(sc_meter_beats(meter))/\(sc_meter_unit(meter))"
    }

    /// The selected track's telemetry.
    var selected: TrackTelemetry { tracks[selectedTrack] }

    func command(_ c: SCCommand, track: Int? = nil) {
        core.send(c, track: track ?? selectedTrack)
    }

    /// A transport button or tap: sent unless nothing is rendering (`AudioEngine.Status.takesCommands`), as it would
    /// only take effect later, unexpectedly. (The model's own commands, e.g. a load's, go with their pastes in `command`.)
    func transport(_ c: SCCommand, track: Int? = nil) {
        guard audioStatus.takesCommands else { return }
        command(c, track: track)
    }

    /// Deletes the track's recording and puts its calipers back around the whole (next) recording.
    func clearTrack(_ track: Int? = nil) {
        let t = track ?? selectedTrack
        command(SC_CMD_CLEAR, track: t)
        set(SC_P_START, ParamSpec(SC_P_START).defaultValue, track: t)
        set(SC_P_END, ParamSpec(SC_P_END).defaultValue, track: t)
    }

    /// A first take still open (not yet told to stop): PLAY closes it rather than pausing.
    var hasOpenTake: Bool { tracks.contains { $0.status.status == SC_TRACK_RECORDING && !$0.status.isFinishing } }

    /// What PLAY does now: pause everything that runs, unless a first take is open (then PLAY closes it).
    var playPauses: Bool { !hasOpenTake && tracks.contains { $0.status.isRunning } }

    /// The PLAY / PAUSE button.
    func playPressed() {
        if playPauses { pauseAll() } else { playAll() }
    }

    /// PLAY: close every open first take into playback and start every stopped track. A track already cued stays
    /// cued, one counting in to an overdub stays armed, and one finishing its take on the bar line is left to it.
    func playAll() {
        for (t, st) in tracks.map(\.status).enumerated() where !st.isCued && !st.isCountingIn && !st.isFinishing
            && (st.status == SC_TRACK_STOPPED || st.status == SC_TRACK_RECORDING) {
            transport(SC_CMD_PLAY, track: t)
        }
    }

    /// Tapping the selected track's pad: play or pause it (a recording take closes into playback, as PLAY does).
    func playPauseTrack(_ t: Int) {
        guard tracks.indices.contains(t) else { return }
        let st = tracks[t].status
        guard !st.isEmpty, !st.isCountingIn, !st.isFinishing else { return }
        transport(SC_CMD_PLAY, track: t)
    }

    /// PAUSE: pause every running track where its tape head is.
    func pauseAll() {
        for t in tracks.indices where tracks[t].status.isRunning { transport(SC_CMD_PLAY, track: t) }
    }

    /// Stop every track and send each back to its loop start, so PLAY starts them lined up.
    func stopAll() {
        for t in tracks.indices where !tracks[t].status.isEmpty { transport(SC_CMD_STOP, track: t) }
    }

    var mode: SCPlayMode { SCPlayMode(rawValue: UInt32(value(SC_P_MODE))) }

    func setMode(_ m: SCPlayMode) { set(SC_P_MODE, Float(m.rawValue)) }
}
