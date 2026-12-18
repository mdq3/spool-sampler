import Observation
import SamplerCore

/// The spectra the EQ panel and the mixer's EQ previews draw over their curves, analysed only while they are on
/// screen (`refresh`).
@Observable @MainActor
final class EQSpectra {
    /// While the EQ panel is up: the selected track's spectrum into and out of the EQ, at `EQAnalyzer.frequencies`.
    private(set) var panel = EQAnalyzer.Spectrum()
    /// While the mixer's strips are up: each track's spectrum out of its EQ, at `EQAnalyzer.frequencies`.
    private(set) var strips = [[Float]](repeating: [], count: CoreEngine.trackCount)
    @ObservationIgnored private var panelAnalyzer = EQAnalyzer()
    @ObservationIgnored private var stripAnalyzers = (0..<CoreEngine.trackCount).map { _ in EQAnalyzer() }

    /// The EQ panel's spectra, for the track it shows.
    func refreshPanel(core: CoreEngine, track: Int) {
        let (pre, post) = core.eqScope(track: track)
        panel = panelAnalyzer.analyze(pre: pre, post: post, track: track, sampleRate: core.sampleRate)
    }

    /// The mixer's EQ previews' spectra, for every track.
    func refreshStrips(core: CoreEngine) {
        for t in strips.indices {
            let (pre, post) = core.eqScope(track: t)
            let levels = stripAnalyzers[t].analyze(pre: pre, post: post, track: t, sampleRate: core.sampleRate).post
            if levels != strips[t] { strips[t] = levels }
        }
    }
}

/// The EQ curves, drawn from the params.
extension AppModel {
    /// The selected track's EQ curve at `EQAnalyzer.frequencies` (flat while it is off).
    var eqCurve: [Float] { eqCurves().total }

    /// The selected track's EQ curves at `EQAnalyzer.frequencies`: the whole EQ, and each stage alone (indexed by
    /// `EQBand.rawValue`), drawn from the values as they are set (a modulated one as it sounds now), so a node being
    /// dragged and its curve move together. While the EQ is off the whole is flat (that is what is heard), but the
    /// stages keep their shapes so it can still be set up.
    func eqCurves() -> (total: [Float], stages: [[Float]]) {
        let freqs = EQAnalyzer.frequencies
        let params = eqParams()
        let stages = EQBand.all.map { core.eqCurve(params: params, stage: $0.rawValue, hz: freqs) }
        guard value(SC_P_EQ_ON) > 0.5 else { return ([Float](repeating: 0, count: freqs.count), stages) }
        let total = freqs.indices.map { i in stages.reduce(0) { $0 + $1[i] } }
        return (total, stages)
    }

    /// A track's whole EQ curve at `hz`, drawn as `eqCurves` draws it, except that while the EQ is off it is the curve
    /// the EQ would have (for the mixer's previews, which grey it out).
    func eqPreview(track: Int, hz: [Float]) -> [Float] {
        core.eqCurve(params: eqParams(track: track), stage: -1, hz: hz)
    }

    /// One EQ stage's gain at a frequency (where its node sits on its own curve).
    func eqStageDB(_ band: EQBand, at hz: Float) -> Float {
        core.eqCurve(params: eqParams(), stage: band.rawValue, hz: [hz])[0]
    }

    /// A mixer strip's EQ button: selects its track and turns to the EQ tab.
    func showEQ(track: Int) {
        selectedTrack = track
        nav.mixTab = .eq
    }

    /// A track's values (the selected one's by default) for drawing its EQ: as set, or as they sound now when an LFO
    /// moves them.
    private func eqParams(track: Int? = nil) -> [Float] {
        let t = track ?? selectedTrack
        var params = (0..<CoreEngine.trackParamCount).map { value(SCParamID(rawValue: UInt32($0)), track: t) }
        for slot in 0..<Int(SC_NUM_MODS) {
            guard value(sc_mod_param(Int32(slot), SC_MOD_ON), track: t) > 0.5,
                  value(modDepthParam(slot: slot, track: t), track: t) != 0 else { continue }
            let dest = sc_mod_dest_param(Int32(value(sc_mod_param(Int32(slot), SC_MOD_DEST), track: t).rounded()))
            if EQBand.containing(dest) != nil, let e = effectiveValue(dest, track: t) { params[Int(dest.rawValue)] = e }
        }
        return params
    }
}
