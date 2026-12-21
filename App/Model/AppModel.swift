import AudioHost
import Foundation
import PlatformUI
import SwiftUI
import Observation
import SamplerCore

/// The app's state: the params (mirrored from the core), the selected track and each track's telemetry, polled from
/// the core at ~30 Hz (`tick`). Its parts live beside it: `nav` (where the user is), `edits` (sample edits and undo),
/// `cpu`, `spectra`; the param helpers, transport, EQ curves and projects are extensions in their own files.
@MainActor
@Observable
final class AppModel {
    static let waveformBins = 320

    @ObservationIgnored let core: CoreEngine
    @ObservationIgnored let audio: AudioEngine
    @ObservationIgnored let specs: [ParamSpec]
    /// Where projects are: the device's own folder, then iCloud Drive's once `useICloud` finds it.
    @ObservationIgnored var projectStore: ProjectStore
    /// True once projects are in iCloud Drive.
    var projectsInICloud = false
    /// iOS: bring the projects kept on the device into iCloud (the Mac's are saved wherever its Save dialog says).
    @ObservationIgnored var movesLocalProjectsToICloud = false
    @ObservationIgnored var iCloudWatch: ICloudWatch?

    var selectedTrack = 0 {
        didSet { if oldValue != selectedTrack { refreshWaveform(force: true) } }
    }
    /// Where the user is: the tray, its page and what each page has picked.
    let nav = Navigation()
    /// The header's CPU meter.
    let cpu = CpuStats()
    /// The EQ panel's and mixer's spectra.
    let spectra = EQSpectra()
    /// The REVERB tab's spectrogram of the reverb's return, analysed only while it is on screen.
    let reverbSpectrogram = ReverbSpectrogram()
    /// The DELAY tab's echoes: the hits going into the delay, followed only while it is on screen.
    let delayEchoes = DelayEchoes()
    /// Copy, paste, trim, reverse, normalize and undo of a track's sample.
    @ObservationIgnored private(set) lazy var edits = SampleEditor(model: self)

    /// Each param's value as set, one observable cell each, so a control redraws when its own param changes only.
    @ObservationIgnored private let trackValues: [[Cell<Float>]]
    @ObservationIgnored private let globalValues: [Cell<Float>]
    /// Each track's telemetry from the core (status, levels, head, modulated values), observed piece by piece.
    @ObservationIgnored let tracks: [TrackTelemetry]
    /// Every track's whole state, for actions and tests: a view reading it redraws on every tick while anything
    /// plays, so views read the piece of `tracks` they show instead.
    var states: [SCTrackState] { tracks.map(\.state) }
    private(set) var waveform: [Float] = []
    /// Grain mode: a line where each recent grain of the selected track started, fading out over its life.
    private(set) var grainLines: [GrainLine] = []
    /// The selected track's spawn count already turned into lines (sc_grain_spawns), and the track it counts.
    private var grainSeen: UInt32 = 0
    private var grainTrack: Int?
    private(set) var masterPeak: Float = 0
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
        didSet {
            if currentProject != nil { untitledName = nil }
            guard oldValue?.id != currentProject?.id else { return }
            projectStore.setLastOpened(currentProject?.id)
            if let id = currentProject?.id { projectStore.noteRecent(id) }
        }
    }
    /// The project as last saved or loaded, or the empty project at launch and after New Project (see
    /// `hasUnsavedChanges`).
    @ObservationIgnored var savedState: SavedState? {
        didSet { noteSavedTapes() }
    }
    /// Whether the project differs from its saved state (the Mac's edited dot): kept up cheaply by `updateEdited`.
    var isEdited = false
    /// The name of an untitled project that came with one (opened from a `.spoolz`): `displayName`, the Save dialog's.
    var untitledName: String?
    /// Whether `start()` reopens the project open last time (not when the app was opened with a file).
    @ObservationIgnored var reopensLastProject = true
    @ObservationIgnored var editWatch = EditWatch()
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
            (0..<CoreEngine.trackParamCount).map { Cell(core.get(SCParamID(rawValue: UInt32($0)), track: t)) }
        }
        globalValues = (CoreEngine.trackParamCount..<CoreEngine.paramCount).map {
            Cell(core.get(SCParamID(rawValue: UInt32($0)), track: 0))
        }
        tracks = (0..<CoreEngine.trackCount).map {
            TrackTelemetry(state: core.state(track: $0), effective: core.effectiveParams(track: $0))
        }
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
        await useICloud()
        // After the audio is up, so samples are converted to the running sample rate.
        await reopenLastProject()
    }

    // MARK: - Params

    func spec(_ p: SCParamID) -> ParamSpec { specs[Int(p.rawValue)] }

    func value(_ p: SCParamID, track: Int? = nil) -> Float {
        let i = Int(p.rawValue)
        if i >= CoreEngine.trackParamCount { return globalValues[i - CoreEngine.trackParamCount].value }
        return trackValues[track ?? selectedTrack][i].value
    }

    /// Post-modulation value for a track, the selected one by default (nil for globals).
    func effectiveValue(_ p: SCParamID, track: Int? = nil) -> Float? {
        let i = Int(p.rawValue), e = tracks[track ?? selectedTrack].effective
        return i < e.count ? e[i].value : nil
    }

    func set(_ p: SCParamID, _ v: Float, track: Int? = nil) {
        let t = track ?? selectedTrack
        // With KEY snapping, FILTER itself stores whole notes, so the dial steps from one to the next.
        let v = p == SC_P_FILTER && filterSnapsToNotes(track: t) ? snapFilter(v, track: t) : v
        let stored = core.set(p, v, track: t)
        let i = Int(p.rawValue)
        if i >= CoreEngine.trackParamCount {
            globalValues[i - CoreEngine.trackParamCount].update(stored)
        } else {
            trackValues[t][i].update(stored)
        }
        if (p == SC_P_FILTER_TYPE || p == SC_P_FILTER_KEY || p == SC_P_FILTER_ROOT) && filterSnapsToNotes(track: t) {
            set(SC_P_FILTER, value(SC_P_FILTER, track: t), track: t)
        }
    }

    // MARK: - Clock

    /// The tempo clock (bar, beat, whether it runs and clicks) as of the last tick.
    private(set) var clock = SCClockState()

    /// Tracks whose waveform must be redrawn once their pending paste lands.
    @ObservationIgnored var pastedTracks: Set<Int> = []

    /// The view as at launch: track 1 selected, the tray closed on its first page, LFO 1, the top effect, the mixer.
    func resetView() {
        nav.reset()
        selectedTrack = 0
    }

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
        core.scrub(track: t, active: false, position: tracks[t].state.playhead)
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

    /// Pulls the core's telemetry into the model (internal so tests can drive it after rendering).
    func tick() {
        // Each piece is assigned only when it changed (see TrackTelemetry): a view redraws only for what it shows.
        for (t, track) in tracks.enumerated() {
            track.update(state: core.state(track: t), effective: core.effectiveParams(track: t), scope: core.scope(track: t))
        }
        edits.dropStaleUndos()
        masterPeak = core.masterPeak
        cpu.update(core.cpuLoad())
        let c = core.clockState
        if c.running != clock.running || c.clicking != clock.clicking || c.bar != clock.bar || c.beat != clock.beat
            || c.beatsPerBar != clock.beatsPerBar {
            clock = c // the phase alone doesn't redraw anything
        }
        if nav.eqShown { spectra.refreshPanel(core: core, track: selectedTrack) }
        if nav.mixerShown { spectra.refreshStrips(core: core) }
        // The DELAY and REVERB tabs' pictures keep collecting while their tabs are hidden (cheap: drawing happens only on
        // screen), so coming back shows what is ringing now rather than starting empty. Not in the background.
        if !AppActivity.isInBackground {
            // What goes into the delay: each track's output peak times its (modulated) delay send.
            let send = Int(SC_P_SEND_DELAY.rawValue)
            let level = tracks.map { $0.peak * $0.effective[send].value }.max() ?? 0
            delayEchoes.update(level: level, at: Date.timeIntervalSinceReferenceDate, seconds: delaySeconds,
                               feedback: value(SC_G_DELAY_FEEDBACK))
            reverbSpectrogram.update(core.reverbScope(), sampleRate: core.sampleRate)
        }
        if !pastedTracks.isEmpty && !core.pastePending {
            if pastedTracks.contains(selectedTrack) { refreshWaveform(force: true) }
            pastedTracks.removeAll()
        }
        pumpPastes()
        updateGrainLines()
        refreshWaveform(force: false)
        updateEdited()
    }

    func refreshWaveformNow() { refreshWaveform(force: true) }

    /// Ages the grain lines by a tick and adds a line for each grain started since the last tick.
    private func updateGrainLines() {
        let t = selectedTrack
        guard selected.status.mode == SC_MODE_GRAIN else {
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

    private func refreshWaveform(force: Bool) {
        let t = selectedTrack
        let st = core.state(track: t)
        let writing = st.status == SC_TRACK_RECORDING || st.status == SC_TRACK_OVERDUBBING
        guard force || writing || st.lengthSeconds != lastLengths[t] else { return }
        lastLengths[t] = st.lengthSeconds
        waveform = core.waveform(track: t, bins: Self.waveformBins)
    }
}