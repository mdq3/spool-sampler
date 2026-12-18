import Observation
import SamplerCore

/// Edits of a track's finished sample: copy and paste between tracks, trim to the calipers, reverse, normalize, and
/// one step of undo per track. Each copies the tape out of the core, changes it here and pastes it back.
@Observable @MainActor
final class SampleEditor {
    /// What a track held before its last trim / reverse / normalize / paste, to put back.
    struct Undo {
        let edit: String
        let clip: SampleClip
        let start: Float
        let end: Float
    }

    /// Peak level normalizing aims for: 1 dB below full scale, leaving headroom for the effects.
    static let normalizePeak: Float = 0.891

    @ObservationIgnored private unowned let model: AppModel
    /// The sample copied with a track pad's Copy, for Paste.
    private(set) var clipboard: SampleClip?
    /// One step of undo per track. Dropped when the tape changes some other way (a new recording,
    /// an overdub, a clear or a loaded project), since putting the old tape back would lose that.
    private(set) var undos: [Undo?] = Array(repeating: nil, count: CoreEngine.trackCount)

    init(model: AppModel) { self.model = model }

    private var core: CoreEngine { model.core }

    func copy(_ track: Int) {
        clipboard = core.copySample(track: track)
    }

    /// Replaces the track's sample with the clipboard's and selects the track. It arrives stopped, calipers around all of it.
    func paste(_ track: Int) {
        guard let clip = clipboard else { return }
        model.selectedTrack = track
        // A recording would keep writing to the old tape: end it first (the paste then replaces it).
        let st = model.tracks[track].status
        if st.status == SC_TRACK_RECORDING { model.command(SC_CMD_STOP, track: track) }
        if st.isCountingIn { model.command(SC_CMD_RECORD, track: track) } // and a count-in is called off
        replace(track, with: clip, start: defaultStart, end: defaultEnd, resume: false, edit: "Paste")
    }

    /// The edit the track's Undo would take back ("Trim", "Normalize"…), or nil if there is none.
    func undoableEdit(_ track: Int) -> String? { undos[track]?.edit }

    /// Puts back the tape and calipers from before the track's last edit.
    func undo(_ track: Int) {
        guard let u = undos[track], canEdit(track) else { return }
        if replace(track, with: u.clip, start: u.start, end: u.end, resume: model.tracks[track].status.isRunning) {
            undos[track] = nil
        }
    }

    func clearUndos() {
        for t in undos.indices where undos[t] != nil { undos[t] = nil }
    }

    /// The tape changed under the undo (recorded over, overdubbed or cleared): it no longer applies. Each tick.
    func dropStaleUndos() {
        for t in undos.indices where undos[t] != nil {
            let s = model.tracks[t].status.status
            if s == SC_TRACK_EMPTY || s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING { undos[t] = nil }
        }
    }

    /// Whether the track holds a finished sample that the edits can work on.
    func canEdit(_ track: Int) -> Bool {
        let s = model.tracks[track].status.status
        return s != SC_TRACK_EMPTY && s != SC_TRACK_RECORDING
    }

    /// Whether the calipers leave out part of the sample (so Trim has something to cut).
    func canTrim(_ track: Int) -> Bool {
        let (a, b) = caliperRange(track)
        return canEdit(track) && (a > 0.0005 || b < 0.9995)
    }

    /// Cuts the sample down to what lies between the calipers, which then open to the whole of it.
    func trim(_ track: Int) {
        guard canEdit(track), let clip = core.copySample(track: track) else { return }
        let n = clip.left.count
        let (a, b) = caliperRange(track)
        let from = min(n - 1, Int((Double(a) * Double(n)).rounded()))
        let to = max(from + 1, min(n, Int((Double(b) * Double(n)).rounded())))
        let fade = min((to - from) / 4, Int(0.003 * core.sampleRate)) // new seam: no click at the loop point
        var l = Array(clip.left[from..<to]), r = Array(clip.right[from..<to])
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            l[i] *= g; r[i] *= g
            l[l.count - 1 - i] *= g; r[r.count - 1 - i] *= g
        }
        let grid = clip.grid.flatMap { $0.trimmed(to: Double(to - from) / Double(n)) }
        replace(track, with: SampleClip(left: l, right: r, grid: grid), start: defaultStart, end: defaultEnd,
                resume: model.tracks[track].status.isRunning, edit: "Trim", before: clip)
    }

    /// Plays the sample backwards. The calipers are mirrored so they keep framing the same audio.
    func reverse(_ track: Int) {
        guard canEdit(track), let clip = core.copySample(track: track) else { return }
        let (a, b) = caliperRange(track)
        replace(track, with: SampleClip(left: clip.left.reversed(), right: clip.right.reversed(), grid: clip.grid),
                start: 1 - b, end: 1 - a, resume: model.tracks[track].status.isRunning, edit: "Reverse", before: clip)
    }

    /// Scales the sample so its loudest peak sits at `normalizePeak`. Silent samples are left alone.
    func normalize(_ track: Int) {
        guard canEdit(track), let clip = core.copySample(track: track) else { return }
        var peak: Float = 0
        for i in clip.left.indices { peak = max(peak, abs(clip.left[i]), abs(clip.right[i])) }
        guard peak > 1e-4 else { return }
        let g = Self.normalizePeak / peak
        let (a, b) = caliperRange(track)
        replace(track, with: SampleClip(left: clip.left.map { $0 * g }, right: clip.right.map { $0 * g }, grid: clip.grid),
                start: a, end: b, resume: model.tracks[track].status.isRunning, edit: "Normalize", before: clip)
    }

    private var defaultStart: Float { ParamSpec(SC_P_START).defaultValue }
    private var defaultEnd: Float { ParamSpec(SC_P_END).defaultValue }

    /// The calipers' span on the track, as fractions of the recording, in order (they may be crossed).
    private func caliperRange(_ track: Int) -> (Float, Float) {
        let s = model.value(SC_P_START, track: track), e = model.value(SC_P_END, track: track)
        return (min(s, e), max(s, e))
    }

    /// Swaps in a new tape with the given calipers. The core leaves it stopped at the loop start;
    /// `resume` starts it again (the command is queued behind the paste, so it lands after it).
    /// With `edit`, the tape it replaces (`before`, or a fresh copy) is kept for the track's Undo.
    @discardableResult
    private func replace(_ track: Int, with clip: SampleClip, start: Float, end: Float, resume: Bool,
                         edit: String? = nil, before: SampleClip? = nil) -> Bool {
        // Only a finished sample is worth keeping: an empty or half-recorded tape has nothing to undo to.
        let old = edit != nil && canEdit(track) ? before ?? core.copySample(track: track) : nil
        let (a, b) = (model.value(SC_P_START, track: track), model.value(SC_P_END, track: track))
        guard core.pasteSample(clip, track: track) else { return false }
        if let edit {
            undos[track] = old.map { Undo(edit: edit, clip: $0, start: a, end: b) }
        }
        model.set(SC_P_START, start, track: track)
        model.set(SC_P_END, end, track: track)
        model.pastedTracks.insert(track)
        if resume { model.command(SC_CMD_PLAY, track: track) }
        return true
    }
}
