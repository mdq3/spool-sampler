import AudioHost
import Foundation
import SamplerCore
import Testing
@testable import Spool

/// The all-track transport, scrub, the page tray and other model state the UI hangs off.
@MainActor
@Suite struct TransportTests {
    /// Track 0 stopped, 1 empty, 2 recording, 3 playing.
    private func mixedTracks() -> AppModel {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.3)
        m.recordSine(track: 3, seconds: 0.3)
        m.command(SC_CMD_STOP, track: 0)
        m.command(SC_CMD_RECORD, track: 2)
        m.render(seconds: 0.5)
        #expect(m.states.map(\.status) == [SC_TRACK_STOPPED, SC_TRACK_EMPTY, SC_TRACK_RECORDING, SC_TRACK_PLAYING])
        return m
    }

    @Test func aModelLetGoFreesItsCore() {
        weak var model: AppModel?
        weak var core: CoreEngine?
        do {
            let m = AppModel.offline()
            m.recordSine(track: 0, seconds: 0.2)
            model = m
            core = m.core
        }
        #expect(model == nil)
        #expect(core == nil) // its deinit destroyed the engine (audio never rendered from it)
    }

    @Test func transportWaitsForAudioThatIsRunning() {
        #expect(AudioEngine.Status.idle.takesCommands)
        #expect(AudioEngine.Status.running(inputEnabled: true).takesCommands)
        #expect(!AudioEngine.Status.interrupted.takesCommands)
        #expect(!AudioEngine.Status.failed("x").takesCommands)
    }

    @Test func playAllStartsStoppedTracksAndClosesOpenTakes() {
        let m = mixedTracks()
        m.playAll()
        m.settle()
        #expect(m.states.map(\.status) == [SC_TRACK_PLAYING, SC_TRACK_EMPTY, SC_TRACK_PLAYING, SC_TRACK_PLAYING])
    }

    /// Recording over playing loops, PLAY closes the take instead of pausing the others.
    @Test func playClosesAnOpenTakeRatherThanPausing() {
        let m = mixedTracks()
        #expect(m.hasOpenTake && !m.playPauses)
        m.playPressed()
        m.settle()
        #expect(m.states.map(\.status) == [SC_TRACK_PLAYING, SC_TRACK_EMPTY, SC_TRACK_PLAYING, SC_TRACK_PLAYING])
        #expect(m.playPauses)
        m.playPressed()
        m.render(seconds: 0.5)
        #expect(m.states.map(\.status) == [SC_TRACK_STOPPED, SC_TRACK_EMPTY, SC_TRACK_STOPPED, SC_TRACK_STOPPED])
    }

    @Test func pauseAllPausesRunningTracksOnly() {
        let m = mixedTracks()
        m.pauseAll()
        m.render(seconds: 0.5)
        #expect(m.states.map(\.status) == [SC_TRACK_STOPPED, SC_TRACK_EMPTY, SC_TRACK_RECORDING, SC_TRACK_STOPPED])
    }

    /// Tapping the selected pad: play / pause that track only; an empty one does nothing.
    @Test func playPauseTrackTogglesOneTrack() {
        let m = mixedTracks()
        m.playPauseTrack(3)
        m.render(seconds: 0.5)
        #expect(m.states[3].status == SC_TRACK_STOPPED && m.states[3].isPaused)
        m.playPauseTrack(0)
        m.playPauseTrack(1)
        m.settle()
        #expect(m.states.map(\.status) == [SC_TRACK_PLAYING, SC_TRACK_EMPTY, SC_TRACK_RECORDING, SC_TRACK_STOPPED])
    }

    @Test func stopAllStopsEverythingThatHasTape() {
        let m = mixedTracks()
        m.stopAll()
        m.render(seconds: 0.5)
        #expect(m.states.map(\.status) == [SC_TRACK_STOPPED, SC_TRACK_EMPTY, SC_TRACK_STOPPED, SC_TRACK_STOPPED])
    }

    @Test func commandsGoToTheSelectedTrackByDefault() {
        let m = AppModel.offline()
        m.selectedTrack = 2
        m.command(SC_CMD_RECORD)
        m.settle()
        #expect(m.status(2) == SC_TRACK_RECORDING)
        #expect(m.status(0) == SC_TRACK_EMPTY)
    }
}

@MainActor
@Suite struct ScrubTests {
    @Test func scrubStaysOnItsTrackForTheWholeTouch() {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.toggleScrubMode()
        #expect(m.isScrubMode)
        m.scrub(to: 0.5, velocity: 0)
        #expect(m.scrubTrack == 0)
        m.selectedTrack = 1
        m.scrub(to: 0.6, velocity: 0)
        #expect(m.scrubTrack == 0)
        m.endScrub()
        #expect(m.scrubTrack == nil)
    }

    @Test func togglingScrubModeEndsATouch() {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.toggleScrubMode()
        m.scrub(to: 0.5, velocity: 0)
        m.toggleScrubMode()
        #expect(m.scrubTrack == nil)
        #expect(!m.isScrubMode)
    }

    @Test func scrubModeIsPerTrack() {
        let m = AppModel.offline()
        m.toggleScrubMode()
        m.selectedTrack = 1
        #expect(!m.isScrubMode)
        m.selectedTrack = 0
        #expect(m.isScrubMode)
    }
}

@MainActor
@Suite struct TrayTests {
    @Test func tappingAPageOpensAndFoldsTheTray() {
        let m = AppModel.offline()
        #expect(!m.nav.trayOpen)
        m.nav.tapPage(.fx)
        #expect(m.nav.trayOpen && m.nav.page == .fx && m.nav.trayOpenings == 1)
        m.nav.tapPage(.fx)
        #expect(!m.nav.trayOpen && m.nav.page == .fx)
        m.nav.tapPage(.mod)
        #expect(m.nav.trayOpen && m.nav.page == .mod && m.nav.trayOpenings == 2)
    }

    @Test func switchingPagesKeepsTheTrayOpen() {
        let m = AppModel.offline()
        m.nav.tapPage(.tape)
        m.nav.tapPage(.source)
        #expect(m.nav.trayOpen && m.nav.page == .source)
        // Same tray, new page: not a new opening.
        #expect(m.nav.trayOpenings == 1)
        m.nav.closeTray()
        #expect(!m.nav.trayOpen)
        m.nav.closeTray()
        #expect(!m.nav.trayOpen && m.nav.trayOpenings == 1)
    }
}

@MainActor
@Suite struct ParamModelTests {
    @Test func setClampsAndMirrorsTheStoredValue() {
        let m = AppModel.offline()
        m.set(SC_P_LEVEL, 5, track: 1)
        #expect(m.value(SC_P_LEVEL, track: 1) == 1)
        #expect(m.value(SC_P_LEVEL, track: 0) == ParamSpec(SC_P_LEVEL).defaultValue)
    }

    @Test func muteAndSoloDecideWhichTracksAreAudible() {
        let m = AppModel.offline()
        #expect((0..<CoreEngine.trackCount).allSatisfy { m.isAudible(track: $0) })
        m.set(SC_P_MUTE, 1, track: 0)
        #expect(!m.isAudible(track: 0) && m.isAudible(track: 1))
        m.set(SC_P_SOLO, 1, track: 2)
        #expect(m.isAudible(track: 2) && !m.isAudible(track: 1))
        m.set(SC_P_SOLO, 1, track: 0) // soloed but muted: mute wins
        #expect(!m.isAudible(track: 0))
    }

    @Test func duckAmountIsDisabledWhileDuckIsOff() {
        let m = AppModel.offline()
        #expect(!m.isDisabled(SC_G_REC_DUCK))
        m.set(SC_G_REC_DUCK_ON, 0)
        #expect(m.isDisabled(SC_G_REC_DUCK))
        #expect(!m.isDisabled(SC_G_REC_DUCK_ON))
        m.set(SC_G_REC_DUCK_ON, 1)
        #expect(!m.isDisabled(SC_G_REC_DUCK))
    }

    @Test func shimmerSettingsAreDisabledWhileShimmerIsOff() {
        let m = AppModel.offline()
        let settings = [SC_G_SHIMMER_TONE, SC_G_SHIMMER_INTERVAL, SC_G_SHIMMER_DETUNE]
        #expect(settings.allSatisfy { m.isDisabled($0) }) // SHIMMER starts at 0
        #expect(!m.isDisabled(SC_G_SHIMMER))
        m.set(SC_G_SHIMMER, 0.5)
        #expect(settings.allSatisfy { !m.isDisabled($0) })
    }

    @Test func soloIsExclusive() {
        let m = AppModel.offline()
        m.toggleSolo(track: 1)
        m.toggleSolo(track: 3)
        #expect((0..<CoreEngine.trackCount).map { m.value(SC_P_SOLO, track: $0) } == [0, 0, 0, 1])
        m.toggleSolo(track: 3)
        #expect((0..<CoreEngine.trackCount).allSatisfy { m.value(SC_P_SOLO, track: $0) == 0 })
    }

    @Test func muteAndSoloCancelEachOther() {
        let m = AppModel.offline()
        m.toggleMute(track: 1)
        m.toggleSolo(track: 1)
        #expect(m.value(SC_P_SOLO, track: 1) == 1 && m.value(SC_P_MUTE, track: 1) == 0)
        m.toggleMute(track: 1)
        #expect(m.value(SC_P_MUTE, track: 1) == 1 && m.value(SC_P_SOLO, track: 1) == 0)
        m.toggleMute(track: 1)
        #expect(m.value(SC_P_MUTE, track: 1) == 0 && m.value(SC_P_SOLO, track: 1) == 0)
        // Other tracks' mutes are left alone.
        m.toggleMute(track: 0)
        m.toggleSolo(track: 2)
        #expect(m.value(SC_P_MUTE, track: 0) == 1)
    }

    @Test func globalsAreSharedByAllTracks() {
        let m = AppModel.offline()
        m.set(SC_G_DELAY_LEVEL, 0.33, track: 2)
        for t in 0..<CoreEngine.trackCount { #expect(approxEqual(m.value(SC_G_DELAY_LEVEL, track: t), 0.33)) }
        #expect(m.effectiveValue(SC_G_DELAY_LEVEL) == nil)
    }

    @Test func fxOrderRoundTripsAndRejectsBadChains() {
        let m = AppModel.offline()
        #expect(m.fxOrder == [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_DIST, SC_FX_FILTER,
                              SC_FX_COMP])
        let reordered = [SC_FX_COMP, SC_FX_FILTER, SC_FX_CHORUS, SC_FX_DIST, SC_FX_PITCH, SC_FX_CRUSH, SC_FX_PHASER, SC_FX_RING]
        m.setFXOrder(reordered)
        #expect(m.fxOrder == reordered)
        m.setFXOrder([SC_FX_CRUSH, SC_FX_CRUSH, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP, SC_FX_DIST])
        #expect(m.fxOrder == reordered)
    }

    @Test func fxPageShowsTheTopEffectUntilOneIsPicked() {
        let m = AppModel.offline()
        #expect(m.fxSlot == SC_FX_CRUSH)
        m.setFXOrder([SC_FX_PHASER, SC_FX_CHORUS, SC_FX_PITCH, SC_FX_CRUSH, SC_FX_FILTER, SC_FX_RING, SC_FX_COMP, SC_FX_DIST])
        #expect(m.fxSlot == SC_FX_PHASER)
        m.fxSlot = SC_FX_RING
        m.setFXOrder([SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP, SC_FX_DIST])
        #expect(m.fxSlot == SC_FX_RING)
    }

    /// The compressor's KEY offers Self, Clock and the other tracks; its NOTE is on the panel only while it is keyed by the
    /// clock.
    @Test func compressorKeyAndNote() {
        let m = AppModel.offline()
        m.selectedTrack = 1
        let first = Int(SC_COMP_KEY_TRACK1.rawValue)
        #expect(m.offeredChoices(SC_P_COMP_KEY) == [0, 1, first, first + 2, first + 3])
        #expect((m.offeredChoices(SC_P_COMP_KEY) ?? []).map { m.display(SC_P_COMP_KEY, Float($0)) }
            == ["Self", "Clock", "T1", "T3", "T4"])
        #expect(!m.shownParams(SC_FX_COMP).contains(SC_P_COMP_NOTE))
        m.set(SC_P_COMP_KEY, Float(SC_COMP_KEY_CLOCK.rawValue))
        #expect(m.shownParams(SC_FX_COMP).contains(SC_P_COMP_NOTE))
        #expect(m.display(SC_P_COMP_NOTE, m.value(SC_P_COMP_NOTE)) == "1/4")
    }

    /// The gain reduction reaches the model: a loud loop through the compressor reads some, switched off none.
    @Test func compressorGainReductionIsPolled() {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.5)
        m.set(SC_P_COMP_THRESH, -40)
        m.set(SC_P_COMP_ON, 1)
        m.render(seconds: 0.3)
        #expect(m.selected.state.compReduction > 3)
        m.set(SC_P_COMP_ON, 0)
        m.render(seconds: 0.2)
        #expect(m.selected.state.compReduction == 0)
    }

    @Test func effectsFollowTheirOnSwitchAndGreyTheirControlsWhenOff() {
        let m = AppModel.offline()
        m.settle()
        #expect(SCInsert.all.allSatisfy { !m.fxIsOn($0) })
        m.set(SC_P_CHORUS_MIX, 0)
        m.set(SC_P_CHORUS_ON, 1)
        m.settle()
        #expect(m.fxIsOn(SC_FX_CHORUS)) // on with no mix: the switch decides
        #expect(!m.fxIsOn(SC_FX_RING))
        #expect(!m.isSwitchedOff(SC_P_CHORUS_RATE))
        #expect(m.isSwitchedOff(SC_P_RING_MIX))
        #expect(m.isSwitchedOff(SC_P_FILTER_ROOT))
        #expect(!m.isSwitchedOff(SC_P_RING_ON)) // the switch itself stays lit
        #expect(!m.isSwitchedOff(SC_P_LEVEL))
    }

    @Test func aSlotTurnedEnvelopeShowsItsControls() {
        let m = AppModel.offline()
        m.nav.modSlot = 1
        #expect(m.envTrigger(slot: 1) == nil)
        #expect(m.modDepthParam(slot: 1) == sc_mod_param(1, SC_MOD_DEPTH))
        #expect(m.modSections.flatMap(\.params).contains(sc_mod_param(1, SC_MOD_SHAPE)))
        m.set(sc_mod_param(1, SC_MOD_TYPE), 1)
        #expect(m.envTrigger(slot: 1) == SC_ENV_LEVEL) // the default trigger
        #expect(m.modDepthParam(slot: 1) == sc_mod_param(1, SC_MOD_ENV_DEPTH))
        let ids = m.modSections.flatMap(\.params)
        #expect(ids.contains(sc_mod_param(1, SC_MOD_ATTACK)) && ids.contains(sc_mod_param(1, SC_MOD_THRESH)))
        #expect(!ids.contains(sc_mod_param(1, SC_MOD_SHAPE)))
        #expect(m.isSwitchedOff(sc_mod_param(1, SC_MOD_ATTACK))) // greyed with its slot off
        #expect(m.display(sc_mod_param(1, SC_MOD_NOTE), m.value(sc_mod_param(1, SC_MOD_NOTE))) == "1/4")
        #expect(m.display(sc_mod_param(1, SC_MOD_TRIGGER), 0) == "Level")
        #expect(m.display(sc_mod_param(1, SC_MOD_TYPE), 1) == "Envelope")
    }

    @Test func otherSlotsOfferOnlyWhatTheirTypeUses() {
        let m = AppModel.offline()
        func offered(_ slot: Int32) -> Set<UInt32> {
            Set(m.modDestGroups(slot: 0).flatMap { $0.options.map { sc_mod_dest_param(Int32($0.value)).rawValue } }
                .filter { Page.modSlot(of: SCParamID(rawValue: $0)) == Int(slot) })
        }
        func fields(_ slot: Int32, _ f: [SCModField]) -> Set<UInt32> { Set(f.map { sc_mod_param(slot, $0).rawValue }) }
        #expect(offered(1) == fields(1, [SC_MOD_RATE, SC_MOD_DEPTH])) // an LFO
        m.set(sc_mod_param(1, SC_MOD_TYPE), Float(SC_MOD_TYPE_ENV.rawValue))
        #expect(offered(1) == fields(1, [SC_MOD_ENV_DEPTH]))
        m.set(sc_mod_param(1, SC_MOD_TYPE), Float(SC_MOD_TYPE_SEQ.rawValue))
        #expect(offered(1) == fields(1, [SC_MOD_DEPTH, SC_MOD_GLIDE]))
        // Already aimed at one its type doesn't use: still listed, so the menu shows what's chosen.
        let rate = (1...Int32(sc_mod_dest_count())).first { sc_mod_dest_param($0) == sc_mod_param(1, SC_MOD_RATE) }!
        m.set(sc_mod_param(0, SC_MOD_DEST), Float(rate))
        #expect(offered(1).contains(sc_mod_param(1, SC_MOD_RATE).rawValue))
    }

    @Test func aSlotTurnedSequenceShowsItsControlsAndSteps() {
        let m = AppModel.offline()
        m.nav.modSlot = 2
        m.set(sc_mod_param(2, SC_MOD_TYPE), Float(SC_MOD_TYPE_SEQ.rawValue))
        #expect(m.modType(slot: 2) == SC_MOD_TYPE_SEQ)
        #expect(m.envTrigger(slot: 2) == nil)
        #expect(m.seqTrigger(slot: 2) == SC_ENV_LOOP) // its own trigger, starting on Loop
        #expect(m.modDepthParam(slot: 2) == sc_mod_param(2, SC_MOD_DEPTH)) // the LFO's DEPTH
        let ids = m.modSections.flatMap(\.params)
        #expect(ids.contains(sc_mod_param(2, SC_MOD_SEQ_TRIGGER)) && ids.contains(sc_mod_param(2, SC_MOD_GLIDE)))
        #expect(!ids.contains(sc_mod_param(2, SC_MOD_TRIGGER)))
        #expect(!ids.contains(sc_mod_param(2, SC_MOD_ATTACK)))
        #expect(m.display(sc_mod_param(2, SC_MOD_TYPE), 2) == "Sequence")
        #expect(AppModel.seqStepParams(slot: 2).count == 8)
        #expect(ModSlotBar.typeTag(m.modType(slot: 2)) == "SEQ")
        #expect(ModSlotBar.typeTag(m.modType(slot: 0)) == "LFO")
        // The envelope's Slice trigger rule holds for sequences too.
        #expect(m.offeredChoices(sc_mod_param(2, SC_MOD_SEQ_TRIGGER))?.contains(Int(SC_ENV_SLICE.rawValue)) == false)
        m.setMode(SC_MODE_CHOP)
        #expect(m.offeredChoices(sc_mod_param(2, SC_MOD_SEQ_TRIGGER)) == nil)
    }

    @Test func anEnvelopeCanFollowLoudness() {
        let m = AppModel.offline()
        m.nav.modSlot = 1
        let decay = sc_mod_param(1, SC_MOD_DECAY), response = sc_mod_param(1, SC_MOD_RESPONSE)
        m.set(sc_mod_param(1, SC_MOD_TYPE), Float(SC_MOD_TYPE_ENV.rawValue))
        #expect(m.modSections.flatMap(\.params).contains(response)) // on Level
        #expect(!m.followsLoudness(slot: 1) && m.caption(decay) == "DECAY") // Threshold by default
        #expect(m.caption(sc_mod_param(1, SC_MOD_THRESH)) == "THRESH")
        m.set(response, Float(SC_MOD_RESPONSE_LOUDNESS.rawValue))
        #expect(m.followsLoudness(slot: 1) && m.caption(decay) == "RELEASE")
        #expect(m.caption(sc_mod_param(1, SC_MOD_THRESH)) == "THRESH") // in both
        // Clock has no loudness to follow: the choice is left off and does nothing.
        m.set(sc_mod_param(1, SC_MOD_TRIGGER), Float(SC_ENV_CLOCK.rawValue))
        #expect(!m.modSections.flatMap(\.params).contains(response))
        #expect(!m.followsLoudness(slot: 1) && m.caption(decay) == "DECAY")
    }

    @Test func aSequenceOnAPitchSnapsToSemitonesDepthReaches() throws {
        let m = AppModel.offline()
        m.set(sc_mod_param(0, SC_MOD_TYPE), Float(SC_MOD_TYPE_SEQ.rawValue))
        #expect(m.seqSemitone(slot: 0) == nil) // on SPEED (not semitones)
        let pitch = (1...sc_mod_dest_count()).first { sc_mod_dest_param($0) == SC_P_GRAIN_PITCH }!
        m.set(sc_mod_param(0, SC_MOD_DEST), Float(pitch))
        m.set(sc_mod_param(0, SC_MOD_DEPTH), 0.25) // a quarter of -24…24: a full bar is 12 semitones
        let q = try #require(m.seqSemitone(slot: 0))
        #expect(abs(q - 1 / 12) < 1e-6)
        #expect(abs(StepEditor.snap(0.52, semitone: q) - 6 / 12) < 1e-6)
        #expect(abs(StepEditor.snap(-0.97, semitone: q) + 1) < 1e-6)
        #expect(StepEditor.snap(1.4, semitone: q) <= 1)
        #expect(StepEditor.snap(0.33, semitone: nil) == 0.33)
        #expect(StepEditor.snap(-2, semitone: nil) == -1)
        m.set(sc_mod_param(0, SC_MOD_DEPTH), 0)
        #expect(m.seqSemitone(slot: 0) == nil)
    }

    @Test func theSliceTriggerIsOfferedInSliceModeOnly() {
        let m = AppModel.offline()
        let trigger = sc_mod_param(0, SC_MOD_TRIGGER)
        let slice = Int(SC_ENV_SLICE.rawValue)
        #expect(m.offeredChoices(trigger)?.contains(slice) == false)
        #expect(m.offeredChoices(trigger)?.count == 4)
        #expect(m.offeredChoices(trigger)?.contains(Int(SC_ENV_INPUT.rawValue)) == true)
        #expect(m.offeredChoices(sc_mod_param(0, SC_MOD_SHAPE)) == nil) // other choices: all of them
        m.setMode(SC_MODE_CHOP)
        #expect(m.offeredChoices(trigger) == nil)
    }

    @Test func theWaveformShowsEachLevelEnvelopesThreshold() throws {
        let m = AppModel.offline()
        #expect(m.envThresholds.isEmpty)
        m.set(sc_mod_param(2, SC_MOD_TYPE), 1)
        m.set(sc_mod_param(2, SC_MOD_THRESH), -12)
        #expect(m.envThresholds.isEmpty) // off
        m.set(sc_mod_param(2, SC_MOD_ON), 1)
        let t = try #require(m.envThresholds.first)
        #expect(m.envThresholds.count == 1 && t.slot == 2)
        #expect(abs(t.gain - 0.2512) < 0.001)
        #expect(abs(t.offset - CGFloat(0.2512.squareRoot() * 0.42)) < 0.001) // the peaks' scale
        #expect(EnvThreshold.label(slot: 2, among: 1) == "ENV")
        #expect(EnvThreshold.label(slot: 2, among: 2) == "ENV 3")
        // Near the top the label drops below its line, clear of the status text.
        #expect(!EnvThreshold.labelBelow(lineY: 120))
        #expect(EnvThreshold.labelBelow(lineY: 30))
        m.setMode(SC_MODE_GRAIN)
        #expect(m.envThresholds.isEmpty) // grains don't follow the tape's peaks
        m.setMode(SC_MODE_LOOP)
        #expect(m.envThresholds.count == 1)
        m.set(sc_mod_param(2, SC_MOD_TRIGGER), Float(SC_ENV_CLOCK.rawValue))
        #expect(m.envThresholds.isEmpty)
        m.set(sc_mod_param(2, SC_MOD_TRIGGER), Float(SC_ENV_INPUT.rawValue))
        #expect(m.envThresholds.isEmpty) // Input's threshold is on the input, not the tape
    }

    @Test func lfosFollowTheirOnSwitch() {
        let m = AppModel.offline()
        #expect(!m.lfoIsOn(slot: 2)) // off by default
        #expect(m.isSwitchedOff(sc_mod_param(2, SC_MOD_DEPTH)))
        #expect(!m.isSwitchedOff(sc_mod_param(2, SC_MOD_ON))) // the switch itself stays lit
        m.set(sc_mod_param(2, SC_MOD_ON), 1)
        #expect(m.lfoIsOn(slot: 2))
        #expect(!m.isSwitchedOff(sc_mod_param(2, SC_MOD_DEST)))
        #expect(m.isSwitchedOff(sc_mod_param(1, SC_MOD_DEST)))
    }

    @Test func doubleTapTogglesFlipEffectsAndLFOs() {
        let m = AppModel.offline()
        #expect(!m.fxIsOn(SC_FX_PHASER))
        m.toggleFX(SC_FX_PHASER)
        #expect(m.fxIsOn(SC_FX_PHASER))
        m.toggleFX(SC_FX_PHASER)
        #expect(!m.fxIsOn(SC_FX_PHASER))
        m.toggleLFO(slot: 3)
        #expect(m.lfoIsOn(slot: 3))
        m.toggleLFO(slot: 3)
        #expect(!m.lfoIsOn(slot: 3))
    }

    @Test func lfoRateReadsAsLoopsWhenSynced() {
        let m = AppModel.offline()
        // LFOs start synced to the loop.
        let rate = sc_mod_param(1, SC_MOD_RATE)
        #expect(m.display(rate, 0.5).hasSuffix("loop"))
        m.set(sc_mod_param(1, SC_MOD_SYNC), 0)
        #expect(m.display(rate, 0.5).hasSuffix("Hz"))
        // Each rate follows its own slot's SYNC.
        #expect(m.display(sc_mod_param(0, SC_MOD_RATE), 0.5).hasSuffix("loop"))
    }

    @Test func modeFollowsTheSelectedTrack() {
        let m = AppModel.offline()
        m.setMode(SC_MODE_GRAIN)
        m.selectedTrack = 1
        #expect(m.mode == SC_MODE_LOOP)
        m.selectedTrack = 0
        #expect(m.mode == SC_MODE_GRAIN)
    }
}

@MainActor
@Suite struct EQPanelTests {
    @Test func eqButtonTurnsToTheEQTab() {
        let m = AppModel.offline()
        m.nav.tapPage(.master)
        #expect(m.nav.mixerShown && !m.nav.eqShown)
        m.showEQ(track: 2) // a strip's EQ button: its track, on the EQ tab
        #expect(m.selectedTrack == 2 && m.nav.mixTab == .eq && m.nav.eqShown && !m.nav.mixerShown)
        m.selectedTrack = 1 // a track pad picks another track's EQ
        #expect(m.nav.eqShown)
        m.nav.mixTab = .delay // another tab hides it (and stops the analysis)
        #expect(!m.nav.eqShown)
        #expect(MixTab.allCases == [.mixer, .eq, .delay, .reverb, .clock]) // in signal order
    }

    /// The curves follow a value as soon as it is set (no wait for the audio thread, so a dragged node and its line
    /// move together), and each node's stage alone holds it: a pass is 3 dB down at its corner wherever it goes.
    @Test func curvesFollowTheValuesAtOnce() {
        let m = AppModel.offline()
        m.showEQ(track: 0)
        m.set(SC_P_EQ_ON, 1)
        let freqs = EQAnalyzer.frequencies
        for hz: Float in [120, 400, 1500] {
            m.set(SC_P_EQ_HP_FREQ, hz)
            #expect(abs(m.eqStageDB(.highPass, at: hz) + 3) < 0.1)
        }
        // Resonant: its gain at the cutoff is its Q, where its node sits.
        m.set(SC_P_EQ_HP_Q, 4)
        #expect(abs(m.eqStageDB(.highPass, at: 1500) - EQGraph.passDB(q: 4)) < 0.1)
        #expect(EQBand.highPass.params == [SC_P_EQ_HP_FREQ, SC_P_EQ_HP_Q, SC_P_EQ_HP_SLOPE])
        // 24 dB/oct: steeper, but its node stays put (its gain at the cutoff is still its Q).
        let gentle = m.eqStageDB(.highPass, at: 375)
        m.set(SC_P_EQ_HP_SLOPE, 1)
        #expect(m.eqStageDB(.highPass, at: 375) < gentle - 20)
        #expect(abs(m.eqStageDB(.highPass, at: 1500) - EQGraph.passDB(q: 4)) < 0.1)
        m.set(SC_P_EQ_B2_FREQ, 2000)
        m.set(SC_P_EQ_B2_GAIN, -9)
        let curves = m.eqCurves()
        #expect(abs(m.eqStageDB(.band2, at: 2000) + 9) < 0.05)
        #expect(curves.stages.count == EQBand.all.count)
        for i in freqs.indices { #expect(abs(curves.stages.map { $0[i] }.reduce(0, +) - curves.total[i]) < 0.001) }
        #expect(curves.stages[EQBand.band1.rawValue].allSatisfy { abs($0) < 0.001 })
    }

    @Test func panelShowsTheCurveAndTheSpectrum() {
        let m = AppModel.offline()
        m.nav.tapPage(.master)
        m.recordSine(track: 0)
        m.showEQ(track: 0)
        m.set(SC_P_EQ_ON, 1)
        m.set(SC_P_EQ_B2_FREQ, 2000)
        m.set(SC_P_EQ_B2_GAIN, 12)
        m.render(seconds: 0.2)
        let freqs = EQAnalyzer.frequencies
        // The curve peaks at band 2.
        let peak = freqs[m.eqCurve.indices.max { m.eqCurve[$0] < m.eqCurve[$1] }!]
        #expect(abs(log2(peak / 2000)) < 0.1)
        #expect(abs(m.eqCurve.max()! - 12) < 0.2)
        // The 440 Hz sine shows up on both sides of the EQ, near where it is.
        for levels in [m.spectra.panel.pre, m.spectra.panel.post] {
            #expect(levels.count == freqs.count)
            let loudest = freqs[levels.indices.max { levels[$0] < levels[$1] }!]
            #expect(abs(log2(loudest / 440)) < 0.15)
            #expect(levels.max()! > -20)
        }
        // EQ off: the curve is flat, and EQ params read as switched off.
        m.set(SC_P_EQ_ON, 0)
        m.render(seconds: 0.05)
        #expect(m.eqCurve.allSatisfy { $0 == 0 })
        #expect(m.isSwitchedOff(SC_P_EQ_B2_GAIN))
        // ...but each band keeps its shape, to set it up while it is off.
        #expect(abs(m.eqStageDB(.band2, at: 2000) - 12) < 0.05)
        #expect(abs(m.eqCurves().stages[EQBand.band2.rawValue].max()! - 12) < 0.2)
    }

    /// The mixer's EQ buttons preview each track's own EQ, whichever track is selected, and keep its shape while off.
    @Test func mixerPreviewsEachTracksEQ() {
        let m = AppModel.offline()
        m.selectedTrack = 0
        m.set(SC_P_EQ_B2_FREQ, 2000, track: 2)
        m.set(SC_P_EQ_B2_GAIN, 12, track: 2)
        let hz: [Float] = [100, 2000, 15000]
        let preview = m.eqPreview(track: 2, hz: hz)
        #expect(abs(preview[1] - 12) < 0.2)
        #expect(abs(preview[0]) < 1)
        #expect(m.eqPreview(track: 1, hz: hz).allSatisfy { abs($0) < 0.5 })
    }

    /// While the mixer's strips are up, each track's EQ button gets the spectrum out of its EQ.
    @Test func mixerShowsEachTracksSpectrum() {
        let m = AppModel.offline()
        m.nav.tapPage(.master)
        m.recordSine(track: 1)
        #expect(m.nav.mixerShown)
        m.render(seconds: 0.2)
        let freqs = EQAnalyzer.frequencies
        let levels = m.spectra.strips[1]
        #expect(levels.count == freqs.count)
        #expect(abs(log2(freqs[levels.indices.max { levels[$0] < levels[$1] }!] / 440)) < 0.15)
        #expect(m.spectra.strips[0].allSatisfy { $0 < -60 })
        m.showEQ(track: 1) // the EQ tab instead: the strips' analysis stops
        #expect(!m.nav.mixerShown)
    }
}

/// The header CPU meter's numbers (the core's measurement itself is in the core's CpuLoadTests).
@MainActor
@Suite struct CpuMeterTests {
    @Test func dropoutsCountFromTheLastReset() {
        let m = AppModel.offline()
        var l = [Float](repeating: 0, count: 256), r = l
        func render(at time: Double) {
            sc_note_render_time(m.core.handle, time, 256)
            sc_render(m.core.handle, &l, &r, 256)
        }
        render(at: 0)
        render(at: 512) // skipped one
        m.tick()
        #expect(m.cpu.dropouts == 1)
        #expect(m.cpu.worst >= m.cpu.peak)
        m.cpu.reset()
        #expect(m.cpu.dropouts == 0)
        render(at: 1024) // skipped another
        m.tick()
        #expect(m.cpu.dropouts == 1)
    }

    @Test func peakHoldsThenFalls() {
        let m = AppModel.offline()
        m.render(seconds: 0.1)
        let held = m.cpu.peak
        for _ in 0..<20 { m.tick() } // nothing rendered: the peak read is 0, but the shown one holds
        #expect(m.cpu.peak == held)
        for _ in 0..<200 { m.tick() }
        #expect(m.cpu.peak == 0)
    }
}

/// Grain mode's lines on the waveform (`AppModel.grainLines`).
@MainActor
@Suite struct GrainLineTests {
    @Test func grainsAppearAtTheirSpawnAndFadeOut() {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.5)
        m.setMode(SC_MODE_GRAIN)
        m.set(SC_P_GRAIN_POS, 0.5)
        m.set(SC_P_GRAIN_SPRAY, 0)
        m.set(SC_P_GRAIN_DENSITY, 60)
        m.set(SC_P_GRAIN_SIZE, 100)
        m.render(seconds: 0.02) // starts following the track
        m.render(seconds: 1.0 / 30)
        let first = m.grainLines
        #expect(!first.isEmpty)
        #expect(first.allSatisfy { abs($0.position - 0.5) < 0.01 && $0.fade == 1 })
        m.render(seconds: 1.0 / 30)
        #expect(m.grainLines.contains { $0.fade < 1 }) // last tick's lines are fading
    }

    @Test func linesClearOutsideGrainMode() {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.5)
        m.setMode(SC_MODE_GRAIN)
        m.render(seconds: 0.1)
        m.render(seconds: 0.1)
        #expect(!m.grainLines.isEmpty)
        m.setMode(SC_MODE_LOOP)
        m.render(seconds: 0.05)
        #expect(m.grainLines.isEmpty)
    }

    @Test func linesLiveAsLongAsTheGrainButAtLeastAFewTicks() {
        #expect(GrainLine(position: 0, seconds: 1).life == 30)
        #expect(GrainLine(position: 0, seconds: 0.01).life == GrainLine.minTicks)
        var g: GrainLine? = GrainLine(position: 0, seconds: 0.01)
        for _ in 0..<GrainLine.minTicks { g = g?.aged() }
        #expect(g == nil)
    }
}

@Suite struct StepEditorGlideTests {
    @Test func noGlideJumpsAtEachStep() {
        let line = StepEditor.glideLine([0.5, -0.5], glide: 0)
        #expect(line.map { $0.x } == [0, 0, 1, 1, 2])
        #expect(line.map { $0.y } == [0.5, 0.5, 0.5, -0.5, -0.5])
    }

    @Test func aShortGlideRampsThenHolds() {
        let line = StepEditor.glideLine([1, 0], glide: 0.25)
        #expect(line.map { $0.x } == [0, 0.25, 1, 1.25, 2])
        #expect(line.map { $0.y } == [1, 1, 1, 0, 0])
    }

    @Test func centringMovesEachSlideBetweenTheBarsAndStopsAtTheEnds() {
        // Half a step of glide, drawn a quarter step early: the slide runs from ¾ of the way through the first step to
        // ¼ into the second, and the line is level at both edges (nothing runs round from the last step to the first).
        let line = StepEditor.centred(StepEditor.glideLine([1, 0], glide: 0.5), by: 0.25, count: 2)
        #expect(line.map { $0.x } == [0, 0.25, 0.75, 1.25, 1.75, 2])
        #expect(line.map { $0.y } == [1, 1, 1, 0, 0, 0])
    }

    @Test func aGlideLongerThanAStepNeverReachesTheBar() {
        // Twice a step: the second step ends halfway from the first's value to its own.
        let line = StepEditor.glideLine([1, -1], glide: 2)
        #expect(line.last?.y == 0)
    }
}
