import Foundation
import SwiftUI
import Observation
import SamplerCore

@MainActor
@Observable
final class AppModel {
    static let waveformBins = 320

    @ObservationIgnored let core: CoreEngine
    @ObservationIgnored let audio: AudioEngine
    @ObservationIgnored let specs: [ParamSpec]
    @ObservationIgnored let projectStore: ProjectStore

    var selectedTrack = 0 {
        didSet { if oldValue != selectedTrack { refreshWaveform(force: true) } }
    }
    var page: Page = .tape
    /// Whether the page tray (the selected page's controls) is pulled up over the bottom of the screen.
    var trayOpen = false
    /// Counts tray openings, so each opening can be a fresh tray view.
    private(set) var trayOpenings = 0
    /// The tray's drag in progress (points, positive = down). Kept here rather than in the tray: a
    /// tray dismissed by a swipe can be revived mid-transition when reopened, still carrying the
    /// old offset. Reset as the tray opens, in the same animation, so the recorder's room for the
    /// tray follows the tray exactly.
    var trayDrag: CGFloat = 0
    var modSlot = 0
    /// The effect picked on the FX page, if any yet.
    private var fxPicked: SCInsert?
    /// The effect shown on the FX page: the one picked, else the top of the chain.
    var fxSlot: SCInsert {
        get { fxPicked ?? fxOrder.first ?? SC_FX_FILTER }
        set { fxPicked = newValue }
    }
    var mixTab: MixTab = .mixer
    /// The EQ node picked on its graph.
    var eqBand: EQBand = .band2
    /// While the EQ panel is up: the spectrum into and out of the EQ, at `EQAnalyzer.frequencies`.
    private(set) var eqSpectrum = EQAnalyzer.Spectrum()
    @ObservationIgnored private var eqAnalyzer = EQAnalyzer()
    /// Whether the EQ panel is on screen (so the analysis runs).
    var eqShown: Bool { trayOpen && page == .master && mixTab == .eq }
    /// While the mixer's strips are up: each track's spectrum out of its EQ, at `EQAnalyzer.frequencies`, for the
    /// previews on their EQ buttons.
    private(set) var mixSpectra = [[Float]](repeating: [], count: CoreEngine.trackCount)
    @ObservationIgnored private var mixAnalyzers = (0..<CoreEngine.trackCount).map { _ in EQAnalyzer() }
    /// Whether the mixer's strips are on screen (so their EQ previews' analysis runs).
    var mixerShown: Bool { trayOpen && page == .master && mixTab == .mixer }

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

    /// The selected track's values for drawing its EQ: as set, or as they sound now when an LFO moves them.
    private func eqParams(track: Int? = nil) -> [Float] {
        let t = track ?? selectedTrack
        var params = trackValues[t]
        for slot in 0..<Int(SC_NUM_MODS) {
            guard value(sc_mod_param(Int32(slot), SC_MOD_ON), track: t) > 0.5,
                  value(modDepthParam(slot: slot, track: t), track: t) != 0 else { continue }
            let dest = sc_mod_dest_param(Int32(value(sc_mod_param(Int32(slot), SC_MOD_DEST), track: t).rounded()))
            if EQBand.containing(dest) != nil, let e = effectiveValue(dest, track: t) { params[Int(dest.rawValue)] = e }
        }
        return params
    }

    /// A mixer strip's EQ button: selects its track and turns to the EQ tab.
    func showEQ(track: Int) {
        selectedTrack = track
        mixTab = .eq
    }
    /// Whether the tray stands tall (up to just under the track pads) rather than half the screen.
    var trayIsTall: Bool { page.tallTray }
    /// Whether the clock settings are up: the MIX tray on its CLOCK tab.
    var clockShown: Bool { trayOpen && page == .master && mixTab == .clock }

    /// A page tab was pressed: opens the tray on that page, or folds it if that page is already up.
    func tapPage(_ p: Page) {
        withAnimation(Self.trayAnimation) {
            if trayOpen && page == p {
                trayOpen = false
            } else {
                page = p
                openTray()
            }
        }
    }

    /// The tempo pad was pressed: opens the MIX tray on its CLOCK tab, or folds the tray if that is already up.
    func showClock() {
        withAnimation(Self.trayAnimation) {
            if clockShown {
                trayOpen = false
            } else {
                page = .master
                mixTab = .clock
                openTray()
            }
        }
    }

    private func openTray() {
        if !trayOpen {
            trayOpenings += 1
            trayDrag = 0
        }
        trayOpen = true
    }

    /// The view as at launch: track 1 selected, the tray closed on its first page, LFO 1, the top effect, the mixer.
    func resetView() {
        closeTray()
        selectedTrack = 0
        page = .tape
        modSlot = 0
        fxPicked = nil
        mixTab = .mixer
    }

    func closeTray() {
        guard trayOpen else { return }
        withAnimation(Self.trayAnimation) { trayOpen = false }
    }

    private static let trayAnimation = Animation.spring(response: 0.32, dampingFraction: 0.9)

    private(set) var trackValues: [[Float]]
    private(set) var globalValues: [Float]
    private(set) var states: [SCTrackState]
    /// Post-modulation track params, per track.
    private(set) var effective: [[Float]]
    private(set) var waveform: [Float] = []
    /// Grain mode: a line where each recent grain of the selected track started, fading out over its life.
    private(set) var grainLines: [GrainLine] = []
    /// The selected track's spawn count already turned into lines (sc_grain_spawns), and the track it counts.
    private var grainSeen: UInt32 = 0
    private var grainTrack: Int?
    private(set) var masterPeak: Float = 0
    /// CPU meter (see sc_cpu_load): the render time over the time the buffer lasts, in whole percent so it only
    /// redraws when that changes. `cpuPeak` holds the worst buffer for a second, then falls back.
    private(set) var cpuLoad = 0
    private(set) var cpuPeak = 0
    /// The worst buffer and the buffers the system skipped since the meter was last reset (`resetCpuStats`).
    private(set) var cpuWorst = 0
    private(set) var dropouts = 0
    @ObservationIgnored private var dropoutBase: Int32 = 0
    @ObservationIgnored private var dropoutTotal: Int32 = 0
    @ObservationIgnored private var cpuPeakHeld = 0 // ticks the shown peak still holds
    /// Live output of each track, for the track pads.
    private(set) var scopes = [[Float]](repeating: [], count: CoreEngine.trackCount)
    private(set) var audioStatus: AudioEngine.Status = .idle
    /// The microphone is turned off for the app in Settings: playback and resampling still work.
    private(set) var micDenied = false
    /// The user answered iOS's own microphone prompt this launch: no need to ask again so soon.
    var micAskedThisLaunch: Bool { audio.micAskedThisLaunch }
    /// Track whose tape head a finger is holding right now.
    private(set) var scrubTrack: Int?

    @ObservationIgnored private var lastLengths = [Float](repeating: -1, count: CoreEngine.trackCount)
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    // MARK: - Projects (see Project.swift)

    /// Saved projects, most recent first.
    var projects: [ProjectInfo] = []
    /// The project last loaded or saved (nil until then, or once it is deleted, or after New Project).
    /// Remembered across launches: `start()` reopens it.
    var currentProject: ProjectInfo? {
        didSet { if oldValue?.id != currentProject?.id { projectStore.setLastOpened(currentProject?.id) } }
    }
    /// The project as last saved or loaded, or the empty project at launch and after New Project (see
    /// `hasUnsavedChanges`).
    @ObservationIgnored var savedState: SavedState?
    /// True while a project is being written or read.
    var projectBusy = false
    /// Samples of a loading project still waiting for the core's paste slot (see `pumpPastes`).
    @ObservationIgnored var pendingPastes: [(Int, SampleClip)] = []

    init(projectStore: ProjectStore = .standard) {
        self.projectStore = projectStore
        let core = CoreEngine()
        self.core = core
        audio = AudioEngine(core: core)
        specs = (0..<CoreEngine.paramCount).map { ParamSpec(SCParamID(rawValue: UInt32($0))) }
        trackValues = (0..<CoreEngine.trackCount).map { t in
            (0..<CoreEngine.trackParamCount).map { core.get(SCParamID(rawValue: UInt32($0)), track: t) }
        }
        globalValues = (CoreEngine.trackParamCount..<CoreEngine.paramCount).map {
            core.get(SCParamID(rawValue: UInt32($0)), track: 0)
        }
        states = (0..<CoreEngine.trackCount).map { core.state(track: $0) }
        effective = (0..<CoreEngine.trackCount).map { core.effectiveParams(track: $0) }
        projects = projectStore.list()
        markSaved(samples: [])
    }

    func start() async {
        audio.onStatusChange = { [weak self] status in
            guard let self else { return }
            audioStatus = status
            micDenied = audio.micDenied
        }
        await audio.start()
        audioStatus = audio.status
        micDenied = audio.micDenied
        startPolling()
        // After the audio is up, so samples are converted to the running sample rate.
        await reopenLastProject()
    }

    // MARK: - Params

    func spec(_ p: SCParamID) -> ParamSpec { specs[Int(p.rawValue)] }

    func value(_ p: SCParamID, track: Int? = nil) -> Float {
        let i = Int(p.rawValue)
        if i >= CoreEngine.trackParamCount { return globalValues[i - CoreEngine.trackParamCount] }
        return trackValues[track ?? selectedTrack][i]
    }

    /// Post-modulation value for a track, the selected one by default (nil for globals).
    func effectiveValue(_ p: SCParamID, track: Int? = nil) -> Float? {
        let i = Int(p.rawValue), e = effective[track ?? selectedTrack]
        return i < e.count ? e[i] : nil
    }

    /// Whether a track is heard: not muted, and either no track is soloed or this one is (mirrors the core).
    func isAudible(track: Int) -> Bool {
        let anySolo = (0..<CoreEngine.trackCount).contains { value(SC_P_SOLO, track: $0) > 0.5 }
        return value(SC_P_MUTE, track: track) < 0.5 && (!anySolo || value(SC_P_SOLO, track: track) > 0.5)
    }

    /// The param a page's slot shows: grain DENSITY and delay TIME become their note value while their SYNC is on
    /// Tempo (each keeps its own value, so switching back finds the free one as it was).
    func shownParam(_ p: SCParamID, track: Int? = nil) -> SCParamID {
        if p == SC_P_GRAIN_DENSITY && value(SC_P_GRAIN_SYNC, track: track) > 0.5 { return SC_P_GRAIN_NOTE }
        if p == SC_G_DELAY_TIME && value(SC_G_DELAY_SYNC) > 0.5 { return SC_G_DELAY_NOTE }
        return p
    }

    /// Whether a knob draws its modulated value: a modulatable param, or the grain note value (moved by an LFO on
    /// DENSITY).
    func showsModulation(_ p: SCParamID) -> Bool { spec(p).isModulatable || p == SC_P_GRAIN_NOTE }

    /// Whether a control is greyed out and ignores input because another setting makes it do nothing: DUCK AMOUNT
    /// while DUCK is off; the compressor's NOTE unless it is keyed by the clock; the comb's KEY while the filter is the
    /// DJ type, and its ROOT unless KEY is a scale.
    func isDisabled(_ p: SCParamID, track: Int? = nil) -> Bool {
        if p == SC_G_REC_DUCK { return value(SC_G_REC_DUCK_ON) < 0.5 }
        if p == SC_P_COMP_NOTE {
            return Int(value(SC_P_COMP_KEY, track: track).rounded()) != Int(SC_COMP_KEY_CLOCK.rawValue)
        }
        if p == SC_P_FILTER_KEY { return value(SC_P_FILTER_TYPE, track: track) < 0.5 }
        if p == SC_P_FILTER_ROOT {
            return value(SC_P_FILTER_TYPE, track: track) < 0.5
                || Int(value(SC_P_FILTER_KEY, track: track).rounded()) <= Int(SC_SCALE_CHROMATIC.rawValue)
        }
        return false
    }

    /// Whether a track's FILTER steps through notes: the comb type with a KEY.
    func filterSnapsToNotes(track: Int? = nil) -> Bool {
        value(SC_P_FILTER_TYPE, track: track) > 0.5 && value(SC_P_FILTER_KEY, track: track) > 0.5
    }

    /// FILTER snapped to the track's KEY and ROOT.
    func snapFilter(_ v: Float, track: Int? = nil) -> Float {
        sc_comb_snap(v, Int32(value(SC_P_FILTER_KEY, track: track).rounded()),
                     Int32(value(SC_P_FILTER_ROOT, track: track).rounded()))
    }

    /// Solo is exclusive: turning it on for a track turns it off on every other track; tapping a soloed
    /// track's solo turns it off (and nothing is soloed). Soloing a muted track unmutes it.
    func toggleSolo(track: Int) {
        let on = value(SC_P_SOLO, track: track) < 0.5
        for t in 0..<CoreEngine.trackCount where t != track && value(SC_P_SOLO, track: t) > 0.5 {
            set(SC_P_SOLO, 0, track: t)
        }
        if on && value(SC_P_MUTE, track: track) > 0.5 { set(SC_P_MUTE, 0, track: track) }
        set(SC_P_SOLO, on ? 1 : 0, track: track)
    }

    /// Mute and solo cancel each other: muting a soloed track also unsolos it.
    func toggleMute(track: Int) {
        let on = value(SC_P_MUTE, track: track) < 0.5
        if on && value(SC_P_SOLO, track: track) > 0.5 { set(SC_P_SOLO, 0, track: track) }
        set(SC_P_MUTE, on ? 1 : 0, track: track)
    }

    func set(_ p: SCParamID, _ v: Float, track: Int? = nil) {
        let t = track ?? selectedTrack
        // With KEY snapping, FILTER itself stores whole notes, so the dial steps from one to the next.
        let v = p == SC_P_FILTER && filterSnapsToNotes(track: t) ? snapFilter(v, track: t) : v
        let stored = core.set(p, v, track: t)
        let i = Int(p.rawValue)
        if i >= CoreEngine.trackParamCount {
            globalValues[i - CoreEngine.trackParamCount] = stored
        } else {
            trackValues[t][i] = stored
        }
        if (p == SC_P_FILTER_TYPE || p == SC_P_FILTER_KEY || p == SC_P_FILTER_ROOT) && filterSnapsToNotes(track: t) {
            set(SC_P_FILTER, value(SC_P_FILTER, track: t), track: t)
        }
    }

    func display(_ p: SCParamID, _ v: Float) -> String {
        let s = spec(p)
        if s.unit == SC_UNIT_MOD_RATE {
            let slot = (Int(p.rawValue) - Int(SC_P_MOD1_SHAPE.rawValue)) / Int(SC_MOD_FIELDS)
            let synced = value(sc_mod_param(Int32(slot), SC_MOD_SYNC)) > 0.5
            return s.format(v, synced: synced)
        }
        if p == SC_P_FILTER && value(SC_P_FILTER_TYPE) > 0.5 {
            return filterSnapsToNotes() ? ParamSpec.formatCombNote(v) : ParamSpec.formatComb(v)
        }
        return s.format(v)
    }

    /// The selected track's insert chain, first effect first.
    var fxOrder: [SCInsert] {
        var order = [Int32](repeating: 0, count: Int(SC_NUM_INSERTS))
        sc_fx_order_decode(Int32(value(SC_P_FX_ORDER)), &order)
        return order.map { SCInsert(rawValue: UInt32($0)) }
    }

    /// An insert is on while its ON switch is, whatever its MIX.
    func fxIsOn(_ fx: SCInsert, track: Int? = nil) -> Bool { value(fx.onParam, track: track) > 0.5 }

    func lfoIsOn(slot: Int, track: Int? = nil) -> Bool { value(sc_mod_param(Int32(slot), SC_MOD_ON), track: track) > 0.5 }

    /// A slot's envelope trigger, or nil while the slot is an LFO.
    func envTrigger(slot: Int, track: Int? = nil) -> SCEnvTrigger? {
        guard value(sc_mod_param(Int32(slot), SC_MOD_TYPE), track: track) > 0.5 else { return nil }
        return SCEnvTrigger(rawValue: UInt32(value(sc_mod_param(Int32(slot), SC_MOD_TRIGGER), track: track).rounded()))
    }

    /// The DEPTH that sets how far a slot moves its destination: an LFO's, or an envelope's (-1…1).
    func modDepthParam(slot: Int, track: Int? = nil) -> SCParamID {
        sc_mod_param(Int32(slot), envTrigger(slot: slot, track: track) == nil ? SC_MOD_DEPTH : SC_MOD_ENV_DEPTH)
    }

    /// A choice param's options when not all are offered: an envelope's Slice trigger only in Slice (Chop) mode; the
    /// compressor's KEY leaves out the track's own number (its own output can't key it).
    func offeredChoices(_ p: SCParamID) -> [Int]? {
        if p == SC_P_COMP_KEY {
            let first = Int(SC_COMP_KEY_TRACK1.rawValue)
            return [Int(SC_COMP_KEY_SELF.rawValue), Int(SC_COMP_KEY_CLOCK.rawValue)]
                + (0..<CoreEngine.trackCount).filter { $0 != selectedTrack }.map { first + $0 }
        }
        guard Page.isModField(p, SC_MOD_TRIGGER), mode != SC_MODE_CHOP else { return nil }
        return [SC_ENV_LEVEL, SC_ENV_CLOCK, SC_ENV_LOOP].map { Int($0.rawValue) }
    }

    /// The selected track's Level-triggered envelopes that are on: each one's slot, THRESH as a gain, and its value
    /// now (0…1), for the line the waveform draws at the threshold.
    var envThresholds: [EnvThreshold] {
        let st = selectedState
        return (0..<Int(SC_NUM_MODS)).compactMap { slot in
            guard lfoIsOn(slot: slot), envTrigger(slot: slot) == SC_ENV_LEVEL else { return nil }
            let db = value(sc_mod_param(Int32(slot), SC_MOD_THRESH))
            let v = withUnsafeBytes(of: st.modValues) { $0.bindMemory(to: Float.self)[slot] }
            return EnvThreshold(slot: slot, gain: pow(10, db / 20), value: v)
        }
    }

    /// The controls the LFO page shows for the selected slot.
    var modSections: [ParamSection] {
        Page.mod.sections(mode: mode, modSlot: modSlot, envTrigger: envTrigger(slot: modSlot))
    }

    /// Flip an effect's ON switch on the selected track (a double tap on its block on the FX rail).
    func toggleFX(_ fx: SCInsert) { set(fx.onParam, fxIsOn(fx) ? 0 : 1) }

    /// Flip an LFO's ON switch on the selected track (a double tap on its block in the LFO bar).
    func toggleLFO(slot: Int) { set(sc_mod_param(Int32(slot), SC_MOD_ON), lfoIsOn(slot: slot) ? 0 : 1) }

    /// Whether a control is greyed out (but still adjustable) because its effect or LFO is switched off.
    func isSwitchedOff(_ p: SCParamID, track: Int? = nil) -> Bool {
        if Page.isModField(p, SC_MOD_ON) { return false }
        if EQBand.containing(p) != nil { return value(SC_P_EQ_ON, track: track) < 0.5 }
        if let slot = Page.modSlot(of: p) { return !lfoIsOn(slot: slot, track: track) }
        if let fx = SCInsert.containing(p), p != fx.onParam { return !fxIsOn(fx, track: track) }
        return false
    }

    func setFXOrder(_ order: [SCInsert]) {
        let code = sc_fx_order_encode(order.map { Int32($0.rawValue) })
        if code >= 0 { set(SC_P_FX_ORDER, Float(code)) }
    }

    func modDestName(slot: Int) -> String {
        let p = sc_mod_param(Int32(slot), SC_MOD_DEST)
        return spec(p).format(value(p))
    }

    // MARK: - Clock

    /// The tempo clock (bar, beat, whether it runs and clicks) as of the last tick.
    private(set) var clock = SCClockState()
    /// When the recent TAP presses were (seconds).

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

    // MARK: - Transport

    var selectedState: SCTrackState { states[selectedTrack] }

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

    /// The sample copied with a track pad's Copy, for Paste.
    private(set) var clipboard: SampleClip?
    /// Tracks whose waveform must be redrawn once their pending paste lands.
    @ObservationIgnored var pastedTracks: Set<Int> = []

    func copySample(_ track: Int) {
        clipboard = core.copySample(track: track)
    }

    /// Replaces the track's sample with the clipboard's and selects the track. It arrives stopped, calipers around all of it.
    func pasteSample(_ track: Int) {
        guard let clip = clipboard else { return }
        selectedTrack = track
        // A recording would keep writing to the old tape: end it first (the paste then replaces it).
        if states[track].status == SC_TRACK_RECORDING { command(SC_CMD_STOP, track: track) }
        if states[track].isCountingIn { command(SC_CMD_RECORD, track: track) } // and a count-in is called off
        replaceSample(track, with: clip, start: defaultStart, end: defaultEnd, resume: false, edit: "Paste")
    }

    // MARK: - Undo (one step per track)

    /// What a track held before its last trim / reverse / normalize / paste, to put back.
    struct SampleUndo {
        let edit: String
        let clip: SampleClip
        let start: Float
        let end: Float
    }

    /// One step of undo per track. Dropped when the tape changes some other way (a new recording,
    /// an overdub, a clear or a loaded project), since putting the old tape back would lose that.
    private(set) var undos: [SampleUndo?] = Array(repeating: nil, count: CoreEngine.trackCount)

    /// The edit the track's Undo would take back ("Trim", "Normalize"…), or nil if there is none.
    func undoableEdit(_ track: Int) -> String? { undos[track]?.edit }

    /// Puts back the tape and calipers from before the track's last edit.
    func undoSampleEdit(_ track: Int) {
        guard let u = undos[track], canEditSample(track) else { return }
        if replaceSample(track, with: u.clip, start: u.start, end: u.end, resume: states[track].isRunning) {
            undos[track] = nil
        }
    }

    func clearUndos() {
        for t in undos.indices where undos[t] != nil { undos[t] = nil }
    }

    // MARK: - Sample edits (copy the tape, change it here, paste it back)

    /// Whether the track holds a finished sample that the edits below can work on.
    func canEditSample(_ track: Int) -> Bool {
        let s = states[track].status
        return s != SC_TRACK_EMPTY && s != SC_TRACK_RECORDING
    }

    /// Whether the calipers leave out part of the sample (so Trim has something to cut).
    func canTrimSample(_ track: Int) -> Bool {
        let (a, b) = caliperRange(track)
        return canEditSample(track) && (a > 0.0005 || b < 0.9995)
    }

    /// Cuts the sample down to what lies between the calipers, which then open to the whole of it.
    func trimSample(_ track: Int) {
        guard canEditSample(track), let clip = core.copySample(track: track) else { return }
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
        replaceSample(track, with: SampleClip(left: l, right: r, grid: grid), start: defaultStart, end: defaultEnd,
                      resume: states[track].isRunning, edit: "Trim", before: clip)
    }

    /// Plays the sample backwards. The calipers are mirrored so they keep framing the same audio.
    func reverseSample(_ track: Int) {
        guard canEditSample(track), let clip = core.copySample(track: track) else { return }
        let (a, b) = caliperRange(track)
        replaceSample(track, with: SampleClip(left: clip.left.reversed(), right: clip.right.reversed(), grid: clip.grid),
                      start: 1 - b, end: 1 - a, resume: states[track].isRunning, edit: "Reverse", before: clip)
    }

    /// Peak level normalizing aims for: 1 dB below full scale, leaving headroom for the effects.
    static let normalizePeak: Float = 0.891

    /// Scales the sample so its loudest peak sits at `normalizePeak`. Silent samples are left alone.
    func normalizeSample(_ track: Int) {
        guard canEditSample(track), let clip = core.copySample(track: track) else { return }
        var peak: Float = 0
        for i in clip.left.indices { peak = max(peak, abs(clip.left[i]), abs(clip.right[i])) }
        guard peak > 1e-4 else { return }
        let g = Self.normalizePeak / peak
        let (a, b) = caliperRange(track)
        replaceSample(track, with: SampleClip(left: clip.left.map { $0 * g }, right: clip.right.map { $0 * g },
                                              grid: clip.grid),
                      start: a, end: b, resume: states[track].isRunning, edit: "Normalize", before: clip)
    }

    private var defaultStart: Float { ParamSpec(SC_P_START).defaultValue }
    private var defaultEnd: Float { ParamSpec(SC_P_END).defaultValue }

    /// The calipers' span on the track, as fractions of the recording, in order (they may be crossed).
    private func caliperRange(_ track: Int) -> (Float, Float) {
        let s = value(SC_P_START, track: track), e = value(SC_P_END, track: track)
        return (min(s, e), max(s, e))
    }

    /// Swaps in a new tape with the given calipers. The core leaves it stopped at the loop start;
    /// `resume` starts it again (the command is queued behind the paste, so it lands after it).
    /// With `edit`, the tape it replaces (`before`, or a fresh copy) is kept for the track's Undo.
    @discardableResult
    private func replaceSample(_ track: Int, with clip: SampleClip, start: Float, end: Float, resume: Bool,
                               edit: String? = nil, before: SampleClip? = nil) -> Bool {
        // Only a finished sample is worth keeping: an empty or half-recorded tape has nothing to undo to.
        let old = edit != nil && canEditSample(track) ? before ?? core.copySample(track: track) : nil
        let (a, b) = (value(SC_P_START, track: track), value(SC_P_END, track: track))
        guard core.pasteSample(clip, track: track) else { return false }
        if let edit {
            undos[track] = old.map { SampleUndo(edit: edit, clip: $0, start: a, end: b) }
        }
        set(SC_P_START, start, track: track)
        set(SC_P_END, end, track: track)
        pastedTracks.insert(track)
        if resume { command(SC_CMD_PLAY, track: track) }
        return true
    }

    /// A first take still open (not yet told to stop): PLAY closes it rather than pausing.
    var hasOpenTake: Bool { states.contains { $0.status == SC_TRACK_RECORDING && !$0.isFinishing } }

    /// What PLAY does now: pause everything that runs, unless a first take is open (then PLAY closes it).
    var playPauses: Bool { !hasOpenTake && states.contains { $0.isRunning } }

    /// The PLAY / PAUSE button.
    func playPressed() {
        if playPauses { pauseAll() } else { playAll() }
    }

    /// PLAY: close every open first take into playback and start every stopped track. A track already cued stays
    /// cued, one counting in to an overdub stays armed, and one finishing its take on the bar line is left to it.
    func playAll() {
        for (t, st) in states.enumerated() where !st.isCued && !st.isCountingIn && !st.isFinishing
            && (st.status == SC_TRACK_STOPPED || st.status == SC_TRACK_RECORDING) {
            transport(SC_CMD_PLAY, track: t)
        }
    }

    /// Tapping the selected track's pad: play or pause it (a recording take closes into playback, as PLAY does).
    func playPauseTrack(_ t: Int) {
        guard states.indices.contains(t), !states[t].isEmpty, !states[t].isCountingIn, !states[t].isFinishing else { return }
        transport(SC_CMD_PLAY, track: t)
    }

    /// PAUSE: pause every running track where its tape head is.
    func pauseAll() {
        for t in states.indices where states[t].isRunning { transport(SC_CMD_PLAY, track: t) }
    }

    /// Stop every track and send each back to its loop start, so PLAY starts them lined up.
    func stopAll() {
        for t in states.indices where !states[t].isEmpty { transport(SC_CMD_STOP, track: t) }
    }

    var mode: SCPlayMode { SCPlayMode(rawValue: UInt32(value(SC_P_MODE))) }

    func setMode(_ m: SCPlayMode) { set(SC_P_MODE, Float(m.rawValue)) }

    // MARK: - Scrub

    /// SCRUB (waveform button): the waveform grabs the tape head instead of moving the calipers.
    var isScrubMode: Bool { value(SC_P_SCRUB) > 0.5 }

    func toggleScrubMode() {
        endScrub()
        set(SC_P_SCRUB, isScrubMode ? 0 : 1)
    }

    /// Finger down/moved at `position` (0...1 of the recording). The track is fixed for the
    /// whole touch, even if the selection changes meanwhile.
    func scrub(to position: Float, velocity: Float) {
        // Set once per touch: an observed write on every move would redraw the UI each event.
        if scrubTrack == nil { scrubTrack = selectedTrack }
        guard let t = scrubTrack else { return }
        core.scrub(track: t, active: true, position: position, velocity: velocity)
    }

    /// Finger up: the tape carries on from where it was left.
    func endScrub() {
        guard let t = scrubTrack else { return }
        scrubTrack = nil
        core.scrub(track: t, active: false, position: states[t].playhead)
    }

    // MARK: - Telemetry polling

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return } // the model is gone: stop polling
                tick()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func updateCpu(_ l: SCCpuLoad) {
        let load = Int((l.load * 100).rounded()), peak = Int((l.peak * 100).rounded())
        if load != cpuLoad { cpuLoad = load }
        if peak >= cpuPeak {
            if peak != cpuPeak { cpuPeak = peak }
            cpuPeakHeld = 30 // a second at the tick rate
        } else if cpuPeakHeld > 0 {
            cpuPeakHeld -= 1
        } else {
            let fallen = max(peak, cpuPeak - 2)
            if fallen != cpuPeak { cpuPeak = fallen }
        }
        if peak > cpuWorst { cpuWorst = peak }
        dropoutTotal = l.dropouts
        let d = Int(dropoutTotal - dropoutBase)
        if d != dropouts { dropouts = d }
    }

    /// Starts the CPU meter's worst buffer and dropout count over.
    func resetCpuStats() {
        cpuWorst = cpuPeak
        dropoutBase = dropoutTotal
        dropouts = 0
    }

    /// Whether two arrays of plain C structs hold the same bytes (C structs aren't Equatable in Swift).
    private static func sameBytes<T>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && a.withUnsafeBytes { x in b.withUnsafeBytes { y in x.elementsEqual(y) } }
    }

    /// Pulls the core's telemetry into the model (internal so tests can drive it after rendering).
    func tick() {
        // Assigned only when they changed: every view that reads them redraws on an assignment (with nothing playing,
        // nothing moves).
        let newStates = (0..<CoreEngine.trackCount).map { core.state(track: $0) }
        if !Self.sameBytes(newStates, states) { states = newStates }
        let newEffective = (0..<CoreEngine.trackCount).map { core.effectiveParams(track: $0) }
        if newEffective != effective { effective = newEffective }
        // The tape changed under the undo (recorded over, overdubbed or cleared): it no longer applies.
        for t in undos.indices where undos[t] != nil {
            let s = states[t].status
            if s == SC_TRACK_EMPTY || s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING { undos[t] = nil }
        }
        masterPeak = core.masterPeak
        updateCpu(core.cpuLoad())
        let c = core.clockState
        if c.running != clock.running || c.clicking != clock.clicking || c.bar != clock.bar || c.beat != clock.beat
            || c.beatsPerBar != clock.beatsPerBar {
            clock = c // the phase alone doesn't redraw anything
        }
        for t in scopes.indices {
            let s = core.scope(track: t)
            if s != scopes[t] { scopes[t] = s }
        }
        if eqShown { refreshEQ() }
        if mixerShown { refreshMixSpectra() }
        if !pastedTracks.isEmpty && !core.pastePending {
            if pastedTracks.contains(selectedTrack) { refreshWaveform(force: true) }
            pastedTracks.removeAll()
        }
        pumpPastes()
        updateGrainLines()
        refreshWaveform(force: false)
    }

    func refreshWaveformNow() { refreshWaveform(force: true) }

    /// Ages the grain lines by a tick and adds a line for each grain started since the last tick.
    private func updateGrainLines() {
        let t = selectedTrack
        guard selectedState.mode == SC_MODE_GRAIN else {
            grainTrack = nil
            if !grainLines.isEmpty { grainLines = [] }
            return
        }
        guard grainTrack == t else { // a new track to follow: start from its next grain
            _ = core.grainSpawns(track: t, seen: &grainSeen, catchUp: true)
            grainTrack = t
            if !grainLines.isEmpty { grainLines = [] }
            return
        }
        var lines = grainLines.compactMap { $0.aged() }
        for s in core.grainSpawns(track: t, seen: &grainSeen) {
            lines.append(GrainLine(position: s.position, seconds: s.seconds))
        }
        if lines.count > GrainLine.maxShown { lines.removeFirst(lines.count - GrainLine.maxShown) }
        if lines != grainLines { grainLines = lines }
    }

    /// The EQ panel's curve and spectra, for the selected track.
    func refreshEQ() {
        let (pre, post) = core.eqScope(track: selectedTrack)
        eqSpectrum = eqAnalyzer.analyze(pre: pre, post: post, track: selectedTrack, sampleRate: core.sampleRate)
    }

    /// The mixer's EQ previews' spectra, for every track.
    func refreshMixSpectra() {
        for t in mixSpectra.indices {
            let (pre, post) = core.eqScope(track: t)
            let levels = mixAnalyzers[t].analyze(pre: pre, post: post, track: t, sampleRate: core.sampleRate).post
            if levels != mixSpectra[t] { mixSpectra[t] = levels }
        }
    }

    private func refreshWaveform(force: Bool) {
        let t = selectedTrack
        let st = core.state(track: t)
        let writing = st.status == SC_TRACK_RECORDING || st.status == SC_TRACK_OVERDUBBING
        guard force || writing || st.lengthSeconds != lastLengths[t] else { return }
        lastLengths[t] = st.lengthSeconds
        waveform = core.waveform(track: t, bins: Self.waveformBins)
    }
}
