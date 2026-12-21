import Foundation
import SamplerCore
import Testing
@testable import Spool

/// Page layout and param metadata: catches a new param that was left off its page, or a page
/// entry that points at the wrong thing.
@MainActor
@Suite struct PageTests {
    @Test func everyModDestinationIsListedOnce() {
        let groups = Page.modDestGroups(mode: nil)
        // No "None": the list starts with the default destination (an LFO's ON switch turns it off).
        #expect(groups.first?.title == "TAPE")
        let first = groups.first?.options.first
        #expect(first?.label == "Speed")
        #expect(first?.value == Int(sc_param_info(sc_mod_param(0, SC_MOD_DEST)).defaultValue))
        let values = groups.flatMap { $0.options.map(\.value) }
        #expect(values.sorted() == Array(1...Int(sc_mod_dest_count())))
    }

    @Test func modDestinationsFollowTheSourceMode() {
        func titles(_ mode: SCPlayMode) -> [String?] { Page.modDestGroups(mode: mode).map(\.title) }
        #expect(titles(SC_MODE_GRAIN).contains("GRAIN") && !titles(SC_MODE_GRAIN).contains("SLICE"))
        #expect(titles(SC_MODE_CHOP).contains("SLICE") && !titles(SC_MODE_CHOP).contains("GRAIN"))
        #expect(!titles(SC_MODE_LOOP).contains("SLICE") && !titles(SC_MODE_LOOP).contains("GRAIN"))
        for mode in SCPlayMode.all {
            let values = Page.modDestGroups(mode: mode).flatMap { $0.options.map(\.value) }
            #expect(Set(values).count == values.count)
            #expect(!titles(mode).contains("OTHER"))
            #expect(titles(mode).first == "TAPE")
        }
    }

    @Test(arguments: 0..<Int(SC_NUM_MODS))
    func anLFOCannotTargetItsOwnRateOrDepth(slot: Int) {
        let params = Page.modDestGroups(mode: SC_MODE_LOOP, slot: slot)
            .flatMap { $0.options.map { sc_mod_dest_param(Int32($0.value)) } }
        for m in 0..<Int32(SC_NUM_MODS) {
            for field in Page.modDestFields {
                #expect(params.contains(sc_mod_param(m, field)) == (Int(m) != slot))
            }
        }
    }

    @Test func everyModDestinationSitsOnAPage() {
        // Destinations nobody placed end up under OTHER: put a new modulatable param on its page.
        let other = Page.modDestGroups(mode: nil).first { $0.title == "OTHER" }
        #expect(other == nil, "unplaced: \(other?.options.map(\.label) ?? [])")
    }

    @Test func modDestLabelsDropTheirSectionName() {
        let mix = Page.modDestGroups(mode: nil).first { $0.title == "MIX" }
        #expect(mix?.options.contains { $0.label == "Level" } == true)
        let crush = Page.modDestGroups(mode: nil).first { $0.title == "BITCRUSH" }
        #expect(crush?.options.map(\.label).contains("Bits") == true)
        let reverb = Page.modDestGroups(mode: nil).first { $0.title == "REVERB" }
        #expect(reverb?.options.map(\.label) == ["Send"])
        let eq = Page.modDestGroups(mode: nil).first { $0.title == "EQ" }
        #expect(eq?.options.map(\.label).prefix(4) == ["High Pass", "High Pass Q", "Band 1 Freq", "Band 1 Gain"])
        #expect(eq?.options.last?.label == "Low Pass Q")
        // The EQ comes last, after the LFOs.
        #expect(Page.modDestGroups(mode: nil).last?.title == "EQ")
        let filter = Page.modDestGroups(mode: nil).first { $0.title == "FILTER" }
        #expect(filter?.options.map(\.label).contains("Size") == true)
    }

    /// The destination list holds only what the track's filter type uses; on the formant type FILTER reads Vowel.
    @MainActor @Test func modDestinationsFollowTheFilterType() {
        let m = AppModel.offline()
        func filterLabels() -> [String] {
            m.modDestGroups(slot: 0).first { $0.title == "FILTER" }?.options.map(\.label) ?? []
        }
        #expect(!filterLabels().contains("Size") && filterLabels().contains("Filter"))
        m.set(SC_P_FILTER_TYPE, SC_FILTER_FORMANT)
        #expect(filterLabels().contains("Size") && filterLabels().contains("Vowel") && !filterLabels().contains("Filter"))
        // Aimed at SIZE, it stays listed (and chosen) after switching back to DJ.
        let size = (1...Int(sc_mod_dest_count())).first { sc_mod_dest_param(Int32($0)) == SC_P_FILTER_SIZE }!
        m.set(sc_mod_param(0, SC_MOD_DEST), Float(size))
        m.set(SC_P_FILTER_TYPE, SC_FILTER_DJ)
        #expect(filterLabels().contains("Size"))
        #expect(!m.modDestGroups(slot: 1).flatMap(\.options).contains { $0.value == size })
    }

    @Test func eqBandsCoverEveryEQParam() {
        let params = EQBand.all.flatMap(\.params)
        let eqIDs = (SC_P_EQ_ON.rawValue + 1)...SC_P_EQ_LP_SLOPE.rawValue
        #expect(Set(params.map(\.rawValue)) == Set(eqIDs))
        #expect(EQBand.containing(SC_P_EQ_B3_SHAPE) == .band3)
        #expect(EQBand.highPass.gainParam == nil && EQBand.band2.shapeParam == nil)
    }

    @Test func everyInsertParamBelongsToExactlyOneEffect() {
        // ROOT is set from KEY's control.
        let listed = SCInsert.all.flatMap { [$0.onParam] + $0.params + [$0.mixParam] }.map(\.rawValue)
            + [SC_P_FILTER_ROOT.rawValue]
        #expect(Set(listed).count == listed.count)
        for id in listed { #expect(SCInsert.containing(SCParamID(rawValue: id)) != nil) }
        let range = SC_P_CRUSH_ON.rawValue...SC_P_COMP_MIX.rawValue
        #expect(Set(listed) == Set(range))
        #expect(Set(SCInsert.all.map(\.title)).count == SCInsert.all.count)
    }

    @Test(arguments: SCPlayMode.all)
    func knobPagesHoldTrackParamsOnce(mode: SCPlayMode) {
        for page in [Page.tape, .source, .mod] {
            let ids = page.sections(mode: mode, modSlot: 1).flatMap(\.params).map { Int($0.rawValue) }
            #expect(!ids.isEmpty)
            #expect(Set(ids).count == ids.count, "\(page) repeats a param")
            // The only globals on a knob page: TAPE's mic settings.
            let duck = [SC_G_REC_DUCK_ON, SC_G_REC_DUCK, SC_G_REC_ECHO_CANCEL].map { Int($0.rawValue) }
            #expect(ids.allSatisfy { $0 < CoreEngine.trackParamCount || duck.contains($0) },
                    "\(page) holds a global")
        }
    }

    @Test func tapeHasTheTracksSyncAndBarsThenTheMicSettings() {
        let sections = Page.tape.sections(mode: SC_MODE_LOOP, modSlot: 0)
        #expect(sections.map(\.title) == ["PLAYBACK", "RECORDING", nil])
        #expect(sections[0].params.contains(SC_P_LAUNCH))
        #expect(sections[0].params.contains(SC_P_SNAP_CALIPER))
        #expect(sections[1].params.contains(SC_P_REC_BARS))
        #expect(sections[2].params == [SC_G_REC_ECHO_CANCEL, SC_G_REC_DUCK_ON, SC_G_REC_DUCK])
    }

    @Test(arguments: 0..<Int(SC_NUM_MODS))
    func modPageShowsItsOwnSlot(slot: Int) {
        let ids = Page.mod.sections(mode: SC_MODE_LOOP, modSlot: slot).flatMap(\.params)
        #expect(ids.contains(sc_mod_param(Int32(slot), SC_MOD_DEST)))
        #expect(ids.contains(sc_mod_param(Int32(slot), SC_MOD_ON)))
        #expect(ids.allSatisfy { Page.modSlot(of: $0) == slot })
    }

    @Test func anEnvelopeSlotShowsWhatItsTriggerListensTo() {
        func ids(_ trigger: SCEnvTrigger?) -> [SCParamID] {
            Page.mod.sections(mode: SC_MODE_LOOP, modSlot: 2, envTrigger: trigger).flatMap(\.params)
        }
        let p = { (field: SCModField) in sc_mod_param(2, field) }
        #expect(ids(nil) == [p(SC_MOD_TYPE), p(SC_MOD_SHAPE), p(SC_MOD_DEST), p(SC_MOD_ON),
                             p(SC_MOD_RATE), p(SC_MOD_DEPTH), p(SC_MOD_SYNC)])
        let env = [p(SC_MOD_TYPE), p(SC_MOD_TRIGGER), p(SC_MOD_DEST), p(SC_MOD_ON),
                   p(SC_MOD_ATTACK), p(SC_MOD_DECAY), p(SC_MOD_ENV_DEPTH)]
        #expect(ids(SC_ENV_LEVEL) == env + [p(SC_MOD_THRESH), p(SC_MOD_RESPONSE)])
        #expect(ids(SC_ENV_INPUT) == env + [p(SC_MOD_THRESH), p(SC_MOD_RESPONSE)])
        #expect(ids(SC_ENV_CLOCK) == env + [p(SC_MOD_NOTE)])
        #expect(ids(SC_ENV_SLICE) == env + [SC_P_SLICES])
        #expect(ids(SC_ENV_LOOP) == env)
        // Each row fills the four columns.
        #expect(ids(nil).map { Page.columnSpan($0) }.reduce(0, +) == 8)
    }

    @Test func aSequenceSlotShowsItsStepControls() {
        func ids(_ trigger: SCEnvTrigger) -> [SCParamID] {
            Page.mod.sections(mode: SC_MODE_CHOP, modSlot: 1, seqTrigger: trigger).flatMap(\.params)
        }
        let p = { (field: SCModField) in sc_mod_param(1, field) }
        let seq = [p(SC_MOD_TYPE), p(SC_MOD_SEQ_TRIGGER), p(SC_MOD_DEST), p(SC_MOD_ON),
                   p(SC_MOD_DEPTH), p(SC_MOD_GLIDE)]
        #expect(ids(SC_ENV_LOOP) == seq)
        #expect(ids(SC_ENV_LEVEL) == seq + [p(SC_MOD_THRESH)])
        #expect(ids(SC_ENV_INPUT) == seq + [p(SC_MOD_THRESH)])
        #expect(ids(SC_ENV_CLOCK) == seq + [p(SC_MOD_NOTE)])
        #expect(ids(SC_ENV_SLICE) == seq + [SC_P_SLICES])
        // The steps themselves are drawn on the step editor, not knobs.
        #expect(!ids(SC_ENV_LOOP).contains(sc_mod_param(1, SC_MOD_STEP1)))
        #expect(Page.modSlot(of: SC_P_MOD2_STEP8) == 1)
        #expect(Page.modSlot(of: sc_mod_param(3, SC_MOD_STEP8)) == 3)
        #expect(Page.isModField(SC_P_MOD3_GLIDE, SC_MOD_GLIDE))
    }

    @Test func modFieldsAreRecognised() {
        #expect(Page.isModDestParam(SC_P_MOD3_DEST))
        #expect(Page.isModField(SC_P_MOD4_SYNC, SC_MOD_SYNC))
        #expect(!Page.isModField(SC_P_MOD4_SYNC, SC_MOD_DEST))
        #expect(!Page.isModDestParam(SC_P_LEVEL))
        #expect(!Page.isModDestParam(SC_G_DELAY_TIME))
    }

    @Test func wideControlsSpanColumns() {
        #expect(Page.columnSpan(SC_P_ORDER) == 4)
        #expect(Page.columnSpan(SC_P_REC_SOURCE) == 2)
        #expect(Page.columnSpan(SC_P_MOD2_SYNC) == 2)
        #expect(Page.columnSpan(SC_P_SPEED) == 1)
        #expect(Page.columnSpan(SC_P_HEAD2) == 1)
        #expect(Page.columnSpan(SC_G_DELAY_REVERSE) == 1)
    }

    @Test func offOnParamsAreSwitches() {
        for p in [SC_P_HEAD2, SC_P_BOUNCE, SC_P_SCRUB, SC_G_DELAY_REVERSE] { #expect(ParamSpec(p).isOnOff) }
        for p in [SC_P_REC_SOURCE, SC_P_MOD1_SYNC, SC_P_MODE, SC_P_LEVEL] { #expect(!ParamSpec(p).isOnOff) }
    }
}

@MainActor
@Suite struct ParamFormatTests {
    @Test func offValuesReadAsMax() {
        #expect(ParamSpec(SC_P_CRUSH_RATE).format(48000) == "MAX")
        #expect(ParamSpec(SC_P_CRUSH_RATE).format(2000) == "2.0k")
        #expect(ParamSpec(SC_P_CRUSH_BITS).format(16) == "MAX")
        #expect(ParamSpec(SC_P_CRUSH_BITS).format(8) == "8.0bit")
    }

    @Test func centredParams() {
        let filter = ParamSpec(SC_P_FILTER), pan = ParamSpec(SC_P_PAN)
        #expect(filter.format(0) == "OPEN")
        #expect(filter.format(-0.5) == "LP 50")
        #expect(filter.format(0.25) == "HP 25")
        #expect(pan.format(0.005) == "C")
        #expect(pan.format(-1) == "L100")
        #expect(pan.format(0.3) == "R30")
    }

    @Test func unitsFormat() {
        #expect(ParamSpec(SC_P_GRAIN_SIZE).format(120) == "120ms")
        #expect(ParamSpec(SC_P_GRAIN_SIZE).format(1000) == "1.00s")
        #expect(ParamSpec(SC_P_LEVEL).format(0.8) == "80%")
        #expect(ParamSpec(SC_P_SPEED).format(-0.5) == "-0.50x")
        #expect(ParamSpec(SC_P_GRAIN_PITCH).format(7) == "+7.0st")
        #expect(ParamSpec(SC_P_PHASER_RATE).format(0.3) == "0.30Hz")
        #expect(ParamSpec(SC_P_RING_FREQ).format(220) == "220Hz")
        #expect(ParamSpec(SC_P_EQ_B2_GAIN).format(3.25) == "+3.2dB" || ParamSpec(SC_P_EQ_B2_GAIN).format(3.25) == "+3.3dB")
        #expect(ParamSpec(SC_P_EQ_B1_GAIN).format(-6) == "-6.0dB")
        #expect(ParamSpec(SC_P_EQ_B3_GAIN).format(0.01) == "0dB")
        #expect(ParamSpec(SC_P_EQ_HP_FREQ).format(20) == "OFF")
        #expect(ParamSpec(SC_P_EQ_LP_FREQ).format(20000) == "OFF")
        #expect(ParamSpec(SC_P_EQ_LP_FREQ).format(12000) == "12.0k")
        #expect(ParamSpec(SC_G_REC_DUCK).format(-12) == "-12dB")
        #expect(ParamSpec(SC_P_MODE).format(Float(SC_MODE_GRAIN.rawValue)) == "Grain"
            || ParamSpec(SC_P_MODE).format(Float(SC_MODE_GRAIN.rawValue)).uppercased() == "GRAIN")
    }

    @Test func everyParamFormatsToSomething() {
        for i in 0..<CoreEngine.paramCount {
            let s = ParamSpec(SCParamID(rawValue: UInt32(i)))
            #expect(s.name != "?" && s.shortName != "?")
            for v in [s.minValue, s.defaultValue, s.maxValue] {
                #expect(!s.format(v).isEmpty, "\(s.name) at \(v)")
            }
        }
    }

    @Test func knobNormRoundTrips() {
        for i in 0..<CoreEngine.paramCount {
            let s = ParamSpec(SCParamID(rawValue: UInt32(i)))
            #expect(approxEqual(s.toNorm(s.minValue), 0, 1e-4), "\(s.name)")
            #expect(approxEqual(s.toNorm(s.maxValue), 1, 1e-4), "\(s.name)")
            for n: Float in [0.1, 0.5, 0.9] where !s.isDiscrete {
                #expect(approxEqual(s.toNorm(s.fromNorm(n)), n, 1e-3), "\(s.name) at \(n)")
            }
        }
    }

    @Test func pitchParamsReadAsSemitonesAndIntervals() {
        #expect(ParamSpec(SC_P_PITCH_SHIFT).format(12) == "+12st")
        #expect(ParamSpec(SC_P_PITCH_SHIFT).format(-5) == "-5st")
        #expect(ParamSpec(SC_P_GRAIN_PITCH).format(3.5) == "+3.5st")
        #expect(ParamSpec(SC_P_PITCH_INTERVAL).format(7) == "5th")
        #expect(ParamSpec(SC_P_PITCH_INTERVAL).format(10) == "m7")
        #expect(ParamSpec(SC_P_PITCH_INTERVAL).format(12) == "OCT")
        #expect(ParamSpec(SC_P_PITCH_INTERVAL).format(0) == "UNISON")
        #expect((0...2).map { ParamSpec(SC_P_PITCH_DIRECTION).format(Float($0)) } == ["Up", "Down", "Both"])
        #expect(SC_FX_PITCH.mixParam == SC_P_PITCH_MIX)
    }

    @Test func fxPanelRowsGiveWideControlsARowOfTheirOwn() {
        // The doubler's direction split sits under SHIFT / INTERVAL, across both columns.
        #expect(SC_FX_PITCH.rows == [[SC_P_PITCH_SHIFT, SC_P_PITCH_INTERVAL], [SC_P_PITCH_DIRECTION],
                                     [SC_P_PITCH_DOUBLE, SC_P_PITCH_MIX]])
        #expect(SC_FX_PHASER.rows == [[SC_P_PHASER_RATE, SC_P_PHASER_DEPTH], [SC_P_PHASER_FEEDBACK, SC_P_PHASER_MIX]])
        // KEY's cell is shared with SIZE (one or the other is shown, or neither: an empty cell), so MIX stays put.
        #expect(SC_FX_FILTER.rows == [[SC_P_FILTER_TYPE], [SC_P_FILTER, SC_P_RESONANCE], [SC_P_FILTER_KEY, SC_P_FILTER_MIX]])
        #expect(SCInsert.alternatives(SC_P_FILTER_KEY) == [SC_P_FILTER_KEY, SC_P_FILTER_SIZE])
        #expect(SC_FX_COMP.rows == [[SC_P_COMP_KEY, SC_P_COMP_NOTE], [SC_P_COMP_THRESH, SC_P_COMP_RATIO],
                                   [SC_P_COMP_ATTACK, SC_P_COMP_RELEASE], [SC_P_COMP_MAKEUP, SC_P_COMP_MIX]])
        #expect(SCInsert.containing(SC_P_COMP_NOTE) == SC_FX_COMP)
        #expect(SCInsert.containing(SC_P_FILTER_SIZE) == SC_FX_FILTER)
        #expect(SC_FX_COMP.title == "COMPRESSOR" && SC_FX_COMP.shortTitle == "COMP")
        #expect(SC_FX_FILTER.shortTitle == SC_FX_FILTER.title)
        #expect(SC_FX_DIST.title == "DISTORTION" && SC_FX_DIST.shortTitle == "DISTORT")
        // TYPE and DRIVE, then BIAS and MIX: a 2 × 2 grid.
        #expect(SC_FX_DIST.rows == [[SC_P_DIST_TYPE, SC_P_DIST_DRIVE], [SC_P_DIST_BIAS, SC_P_DIST_MIX]])
    }

    @Test func compressorFormatting() {
        #expect(ParamSpec(SC_P_COMP_RATIO).format(4) == "4.0:1")
        #expect(ParamSpec(SC_P_COMP_RATIO).format(20) == "20:1")
        #expect(ParamSpec(SC_P_COMP_ATTACK).format(0.5) == "0.5ms")
        #expect(ParamSpec(SC_P_COMP_ATTACK).format(10) == "10ms")
        #expect(ParamSpec(SC_P_COMP_THRESH).format(-18) == "-18dB")
        #expect(ParamSpec(SC_P_COMP_MAKEUP).format(6) == "6dB")
    }

    @MainActor @Test func combTypeShowsFilterAsPitch() {
        let m = AppModel.offline()
        #expect(m.display(SC_P_FILTER, -0.5) == "LP 50")
        m.set(SC_P_FILTER_TYPE, SC_FILTER_COMB)
        #expect(m.display(SC_P_FILTER, 0) == "+30Hz")
        #expect(m.display(SC_P_FILTER, 1) == "+4.0k")
        #expect(m.display(SC_P_FILTER, -1) == "−2.0k")
        #expect(ParamSpec(SC_P_FILTER_TYPE).format(1) == "Comb")
    }

    /// Each filter type's panel holds only what it uses: KEY for the comb, SIZE for the formant type.
    @MainActor @Test func filterPanelShowsEachTypesOwnSettings() {
        let m = AppModel.offline()
        #expect(m.shownParams(SC_FX_FILTER) == [SC_P_FILTER_TYPE, SC_P_FILTER, SC_P_RESONANCE])
        m.set(SC_P_FILTER_TYPE, SC_FILTER_COMB)
        #expect(m.shownParams(SC_FX_FILTER) == [SC_P_FILTER_TYPE, SC_P_FILTER, SC_P_RESONANCE, SC_P_FILTER_KEY])
        m.set(SC_P_FILTER_TYPE, SC_FILTER_FORMANT)
        #expect(m.shownParams(SC_FX_FILTER) == [SC_P_FILTER_TYPE, SC_P_FILTER, SC_P_RESONANCE, SC_P_FILTER_SIZE])
        #expect(ParamSpec(SC_P_FILTER_TYPE).format(2) == "Formant")
    }

    /// The formant type reads FILTER as the vowel it sits on, or the two it blends.
    @MainActor @Test func formantTypeShowsFilterAsVowels() {
        let m = AppModel.offline()
        m.set(SC_P_FILTER_TYPE, SC_FILTER_FORMANT)
        #expect(m.display(SC_P_FILTER, -1) == "U")
        #expect(m.display(SC_P_FILTER, 0) == "A")
        #expect(m.display(SC_P_FILTER, 0.05) == "A")
        #expect(m.display(SC_P_FILTER, 0.25) == "A/E")
        #expect(m.display(SC_P_FILTER, 0.45) == "E")
        #expect(m.display(SC_P_FILTER, 1) == "I")
        #expect(m.caption(SC_P_FILTER) == "VOWEL")
        m.set(SC_P_FILTER_TYPE, SC_FILTER_DJ)
        #expect(m.caption(SC_P_FILTER) == "FILTER")
    }

    @MainActor @Test func keySnapStepsFilterThroughNotes() {
        let m = AppModel.offline()
        let a3 = Float(log(220.0 / 30) / log(4000 / 30.0))
        m.set(SC_P_FILTER, a3 + 0.003)
        m.set(SC_P_FILTER_TYPE, SC_FILTER_COMB)
        #expect(m.value(SC_P_FILTER) == a3 + 0.003) // not snapped until KEY is on
        m.set(SC_P_FILTER_KEY, 1) // turning KEY on snaps the current pitch
        #expect(abs(m.value(SC_P_FILTER) - a3) < 1e-4)
        #expect(m.display(SC_P_FILTER, m.value(SC_P_FILTER)) == "+A3")
        m.set(SC_P_FILTER, -a3 - 0.004) // negative feedback sounds an octave down
        #expect(m.display(SC_P_FILTER, m.value(SC_P_FILTER)) == "−A2")
        #expect(abs(m.value(SC_P_FILTER) + a3) < 1e-4)
        m.set(SC_P_FILTER_KEY, 0)
        m.set(SC_P_FILTER, a3 + 0.003)
        #expect(m.value(SC_P_FILTER) == a3 + 0.003)
    }

    @MainActor @Test func keyScaleAndRootPickTheNotes() {
        let m = AppModel.offline()
        m.set(SC_P_FILTER_TYPE, SC_FILTER_COMB)
        #expect(m.isDisabled(SC_P_FILTER_ROOT)) // KEY off
        m.set(SC_P_FILTER_KEY, Float(SC_SCALE_CHROMATIC.rawValue))
        #expect(m.isDisabled(SC_P_FILTER_ROOT)) // every note: no root
        m.set(SC_P_FILTER_KEY, Float(SC_SCALE_MAJOR.rawValue))
        #expect(!m.isDisabled(SC_P_FILTER_ROOT))
        let cs3 = Float(log(138.59 / 30) / log(4000 / 30.0))
        m.set(SC_P_FILTER, cs3) // C major has no C#: it goes to a neighbour
        #expect(["+C3", "+D3"].contains(m.display(SC_P_FILTER, m.value(SC_P_FILTER))))
        m.set(SC_P_FILTER, cs3)
        m.set(SC_P_FILTER_ROOT, 1) // C# major: changing the root re-snaps, and C# is in it
        m.set(SC_P_FILTER, cs3)
        #expect(m.display(SC_P_FILTER, m.value(SC_P_FILTER)) == "+C#3")
        #expect(m.display(SC_P_FILTER_KEY, Float(SC_SCALE_MINOR_PENT.rawValue)) == "Minor Pent")
        #expect(m.display(SC_P_FILTER_ROOT, 9) == "A")
    }
}

/// SYNC on grain DENSITY and delay TIME: the slot shows a note value on Tempo, and each keeps its own value.
@MainActor
@Suite struct TempoSyncSlotTests {
    @Test func syncSwapsTheKnobForItsNoteValue() {
        let m = AppModel.offline()
        m.set(SC_P_GRAIN_DENSITY, 60)
        #expect(m.shownParam(SC_P_GRAIN_DENSITY) == SC_P_GRAIN_DENSITY)
        m.set(SC_P_GRAIN_SYNC, 1)
        #expect(m.shownParam(SC_P_GRAIN_DENSITY) == SC_P_GRAIN_NOTE)
        #expect(m.display(SC_P_GRAIN_NOTE, m.value(SC_P_GRAIN_NOTE)) == "1/16")
        #expect(m.showsModulation(SC_P_GRAIN_NOTE))
        m.set(SC_P_GRAIN_SYNC, 0)
        #expect(m.value(SC_P_GRAIN_DENSITY) == 60) // the free value is still there

        #expect(m.shownParam(SC_G_DELAY_TIME) == SC_G_DELAY_TIME)
        m.set(SC_G_DELAY_SYNC, 1)
        #expect(m.shownParam(SC_G_DELAY_TIME) == SC_G_DELAY_NOTE)
        #expect(m.display(SC_G_DELAY_NOTE, m.value(SC_G_DELAY_NOTE)) == "1/8D")
        #expect(m.display(SC_G_DELAY_SYNC, 1) == "Tempo")
    }

    @Test func syncsAreTwoWideBesideTheirKnob() {
        #expect(Page.columnSpan(SC_P_GRAIN_SYNC) == 2 && Page.columnSpan(SC_G_DELAY_SYNC) == 2)
        let grain = Page.source.sections(mode: SC_MODE_GRAIN, modSlot: 0).flatMap(\.params)
        #expect(grain.firstIndex(of: SC_P_GRAIN_SYNC) == grain.firstIndex(of: SC_P_GRAIN_DENSITY).map { $0 + 1 })
        // The delay's TIME and FEEDBACK are on its pad (`EchoPad`), with SYNC first among the knobs under it.
        #expect(MixTab.delayParams.first == SC_G_DELAY_SYNC)
        #expect(!MixTab.delayParams.contains(SC_G_DELAY_TIME) && !MixTab.delayParams.contains(SC_G_DELAY_FEEDBACK))
    }
}
