import Foundation
import SamplerCore

/// What the params mean together: which control a slot shows, which are greyed out, how values read, and the
/// switches, mute / solo and FX order that act on several at once. The values themselves are in AppModel.swift.
extension AppModel {
    /// The effect shown on the FX page: the one picked, else the top of the chain.
    var fxSlot: SCInsert {
        get { nav.fxPicked ?? fxOrder.first ?? SC_FX_FILTER }
        set { nav.fxPicked = newValue }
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

    /// The delay's time in seconds as the core plays it: TIME, or on Tempo its note value at the tempo (one longer than
    /// the 4 s the delay holds is halved until it fits, as `Engine::delayTimeMs` does).
    var delaySeconds: Double {
        guard value(SC_G_DELAY_SYNC) > 0.5 else { return Double(value(SC_G_DELAY_TIME)) / 1000 }
        let note = Int32(value(SC_G_DELAY_NOTE).rounded())
        var s = Double(sc_note_quarters(SC_G_DELAY_NOTE, note)) * 60 / Double(max(1, value(SC_G_TEMPO)))
        while s > 4 { s /= 2 }
        return s
    }

    /// Whether a knob draws its modulated value: a modulatable param, or the grain note value (moved by an LFO on
    /// DENSITY).
    func showsModulation(_ p: SCParamID) -> Bool { spec(p).isModulatable || p == SC_P_GRAIN_NOTE }

    /// Whether a control is greyed out and ignores input because another setting makes it do nothing: DUCK AMOUNT
    /// while DUCK is off; the comb's ROOT unless KEY is a scale. (Effect settings that only one of an effect's types or
    /// keys uses are left off its panel instead: `shownParams`.)
    func isDisabled(_ p: SCParamID, track: Int? = nil) -> Bool {
        if p == SC_G_REC_DUCK { return value(SC_G_REC_DUCK_ON) < 0.5 }
        if p == SC_G_SHIMMER_TONE || p == SC_G_SHIMMER_INTERVAL || p == SC_G_SHIMMER_DETUNE { return value(SC_G_SHIMMER) <= 0 }
        if p == SC_P_FILTER_ROOT {
            return !isComb(track: track)
                || Int(value(SC_P_FILTER_KEY, track: track).rounded()) <= Int(SC_SCALE_CHROMATIC.rawValue)
        }
        return false
    }

    /// An effect's settings on its panel: those its type (or key) uses. The filter's KEY is the comb's and its SIZE the
    /// formant type's; the compressor's NOTE is there only while it is keyed by the clock.
    func shownParams(_ insert: SCInsert, track: Int? = nil) -> [SCParamID] {
        insert.params.filter { p in
            switch p {
            case SC_P_FILTER_KEY: isComb(track: track)
            case SC_P_FILTER_SIZE: filterType(track: track) == SC_FILTER_FORMANT
            case SC_P_COMP_NOTE: Int(value(SC_P_COMP_KEY, track: track).rounded()) == Int(SC_COMP_KEY_CLOCK.rawValue)
            default: true
            }
        }
    }

    /// A control's caption: its short name, but the formant filter's FILTER picks the vowel, and the
    /// DECAY of an envelope following loudness is how fast it lets go.
    func caption(_ p: SCParamID, track: Int? = nil) -> String {
        if p == SC_P_FILTER && filterType(track: track) == SC_FILTER_FORMANT { return "VOWEL" }
        if Page.isModField(p, SC_MOD_DECAY), let slot = Page.modSlot(of: p),
           followsLoudness(slot: slot, track: track) { return "RELEASE" }
        return spec(p).shortName
    }

    /// A track's filter type.
    func filterType(track: Int? = nil) -> SCFilterType {
        SCFilterType(rawValue: UInt32(value(SC_P_FILTER_TYPE, track: track).rounded()))
    }

    /// Whether a track's FILTER steps through notes: the comb type with a KEY.
    func filterSnapsToNotes(track: Int? = nil) -> Bool {
        isComb(track: track) && value(SC_P_FILTER_KEY, track: track) > 0.5
    }

    /// Whether a track's filter is the comb type.
    func isComb(track: Int? = nil) -> Bool { filterType(track: track) == SC_FILTER_COMB }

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

    func display(_ p: SCParamID, _ v: Float) -> String {
        let s = spec(p)
        // The formant filter's FILTER as an LFO destination: it picks the vowel.
        if Page.isModDestParam(p), sc_mod_dest_param(Int32(v.rounded())) == SC_P_FILTER, filterType() == SC_FILTER_FORMANT {
            return "Filter Vowel"
        }
        if s.unit == SC_UNIT_MOD_RATE {
            let slot = (Int(p.rawValue) - Int(SC_P_MOD1_SHAPE.rawValue)) / Int(SC_MOD_FIELDS)
            let synced = value(sc_mod_param(Int32(slot), SC_MOD_SYNC)) > 0.5
            return s.format(v, synced: synced)
        }
        if p == SC_P_FILTER && isComb() {
            return filterSnapsToNotes() ? ParamSpec.formatCombNote(v) : ParamSpec.formatComb(v)
        }
        if p == SC_P_FILTER && filterType() == SC_FILTER_FORMANT { return ParamSpec.formatVowel(v) }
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

    /// What a slot is: an LFO, an envelope or a sequence.
    func modType(slot: Int, track: Int? = nil) -> SCModType {
        SCModType(rawValue: UInt32(value(sc_mod_param(Int32(slot), SC_MOD_TYPE), track: track).rounded()))
    }

    private func modTrigger(slot: Int, _ field: SCModField, track: Int?) -> SCEnvTrigger {
        SCEnvTrigger(rawValue: UInt32(value(sc_mod_param(Int32(slot), field), track: track).rounded()))
    }

    /// A slot's envelope trigger, or nil while the slot isn't an envelope.
    func envTrigger(slot: Int, track: Int? = nil) -> SCEnvTrigger? {
        modType(slot: slot, track: track) == SC_MOD_TYPE_ENV ? modTrigger(slot: slot, SC_MOD_TRIGGER, track: track) : nil
    }

    /// What picks a sequence slot's step (its own TRIGGER, SC_MOD_SEQ_TRIGGER), or nil while the slot isn't a sequence.
    func seqTrigger(slot: Int, track: Int? = nil) -> SCEnvTrigger? {
        modType(slot: slot, track: track) == SC_MOD_TYPE_SEQ ? modTrigger(slot: slot, SC_MOD_SEQ_TRIGGER, track: track) : nil
    }

    /// Whether a slot is an envelope following loudness rather than firing at THRESH (Level and Input triggers only).
    func followsLoudness(slot: Int, track: Int? = nil) -> Bool {
        guard let trigger = envTrigger(slot: slot, track: track), [SC_ENV_LEVEL, SC_ENV_INPUT].contains(trigger)
        else { return false }
        return Int(value(sc_mod_param(Int32(slot), SC_MOD_RESPONSE), track: track).rounded())
            == Int(SC_MOD_RESPONSE_LOUDNESS.rawValue)
    }

    /// The DEPTH that sets how far a slot moves its destination: an envelope's (-1…1), or the LFO's (an LFO and a
    /// sequence).
    func modDepthParam(slot: Int, track: Int? = nil) -> SCParamID {
        sc_mod_param(Int32(slot), envTrigger(slot: slot, track: track) == nil ? SC_MOD_DEPTH : SC_MOD_ENV_DEPTH)
    }

    /// A sequence slot's step params, first to last.
    static func seqStepParams(slot: Int) -> [SCParamID] {
        (0..<Int(SC_SEQ_STEPS)).map { sc_mod_param(Int32(slot), SCModField(SC_MOD_STEP1.rawValue + UInt32($0))) }
    }

    /// How long a sequence slot's step lasts, in seconds, so the step editor can draw GLIDE against it: a Clock step is
    /// its note value at the tempo, a Slice step one slice of the loop's pass at SPEED, any other an eighth of the pass
    /// (Level and Input steps wait for hits: drawn as if they came that often). A quarter second without a loop to go by.
    func seqStepSeconds(slot: Int) -> Double {
        let fallback = 0.25
        guard let trigger = seqTrigger(slot: slot) else { return fallback }
        if trigger == SC_ENV_CLOCK {
            let note = sc_mod_param(Int32(slot), SC_MOD_NOTE)
            return Double(sc_note_quarters(note, Int32(value(note).rounded()))) * 60 / Double(max(1, value(SC_G_TEMPO)))
        }
        let start = Double(value(SC_P_START)), end = Double(value(SC_P_END))
        let window = (end > start ? end - start : 1 - start + end) * Double(selected.state.lengthSeconds)
        let speed = Double(abs(value(SC_P_SPEED)))
        guard window > 0, speed > 0.001 else { return fallback }
        let steps = trigger == SC_ENV_SLICE ? max(1, Double(value(SC_P_SLICES).rounded())) : Double(SC_SEQ_STEPS)
        return window / speed / steps
    }

    /// A sequence aimed at semitones (a pitch): the step value one semitone takes, so the step editor can snap to
    /// whole ones. A full bar is DEPTH's share of the destination's range: DEPTH sets how far the bars reach. Nil for
    /// any other destination, or at DEPTH 0.
    func seqSemitone(slot: Int, track: Int? = nil) -> Float? {
        let dest = sc_mod_dest_param(Int32(value(sc_mod_param(Int32(slot), SC_MOD_DEST), track: track).rounded()))
        let s = spec(dest)
        let depth = value(sc_mod_param(Int32(slot), SC_MOD_DEPTH), track: track)
        guard s.unit == SC_UNIT_SEMITONES, depth > 0, s.maxValue > s.minValue else { return nil }
        return 1 / (depth * (s.maxValue - s.minValue))
    }

    /// A choice param's options when not all are offered: an envelope's Slice trigger only in Slice (Chop) mode; the
    /// compressor's KEY leaves out the track's own number (its own output can't key it).
    func offeredChoices(_ p: SCParamID) -> [Int]? {
        if p == SC_P_COMP_KEY {
            let first = Int(SC_COMP_KEY_TRACK1.rawValue)
            return [Int(SC_COMP_KEY_SELF.rawValue), Int(SC_COMP_KEY_CLOCK.rawValue)]
                + (0..<CoreEngine.trackCount).filter { $0 != selectedTrack }.map { first + $0 }
        }
        guard Page.isModField(p, SC_MOD_TRIGGER) || Page.isModField(p, SC_MOD_SEQ_TRIGGER), mode != SC_MODE_CHOP
        else { return nil }
        return [SC_ENV_LEVEL, SC_ENV_CLOCK, SC_ENV_LOOP, SC_ENV_INPUT].map { Int($0.rawValue) }
    }

    /// The selected track's Level-triggered envelopes that are on: each one's slot, THRESH as a gain, and its value
    /// now (0…1), for the line the waveform draws at the threshold. None in Grain mode: overlapping, windowed grains
    /// don't follow the tape's peaks, so a line on them would mislead. Nor for Input: it doesn't listen to the tape.
    var envThresholds: [EnvThreshold] {
        guard mode != SC_MODE_GRAIN else { return [] }
        let mods = selected.modValues
        return (0..<Int(SC_NUM_MODS)).compactMap { slot in
            guard lfoIsOn(slot: slot), envTrigger(slot: slot) == SC_ENV_LEVEL else { return nil }
            let db = value(sc_mod_param(Int32(slot), SC_MOD_THRESH))
            return EnvThreshold(slot: slot, gain: pow(10, db / 20), value: mods[slot])
        }
    }

    /// The controls the LFO page shows for the selected slot.
    var modSections: [ParamSection] {
        Page.mod.sections(mode: mode, modSlot: nav.modSlot, envTrigger: envTrigger(slot: nav.modSlot),
                          seqTrigger: seqTrigger(slot: nav.modSlot))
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
        return display(p, value(p))
    }

    /// An LFO's destination list for the current track (`Page.modDestGroups`), as its effects are set: an effect setting
    /// its type or key doesn't use is left out (unless it is the one chosen), and the formant filter's FILTER reads
    /// Vowel.
    func modDestGroups(slot: Int) -> [ChoiceGroup] {
        let chosen = Int(value(sc_mod_param(Int32(slot), SC_MOD_DEST)).rounded())
        var unused = Set<UInt32>()
        for fx in SCInsert.all {
            let shown = shownParams(fx)
            for p in fx.params where !shown.contains(p) { unused.insert(p.rawValue) }
        }
        // Other slots' settings that their type doesn't use (an envelope has no RATE).
        for m in 0..<Int(SC_NUM_MODS) {
            let used = Page.modDestFields(type: modType(slot: m))
            for field in Page.modDestFields where !used.contains(field) {
                unused.insert(sc_mod_param(Int32(m), field).rawValue)
            }
        }
        let vowel = filterType() == SC_FILTER_FORMANT
        return Page.modDestGroups(mode: mode, slot: slot).compactMap { group in
            let options: [ChoiceGroup.Option] = group.options.compactMap { option in
                let p = sc_mod_dest_param(Int32(option.value))
                if unused.contains(p.rawValue) && option.value != chosen { return nil }
                return p == SC_P_FILTER && vowel ? .init(value: option.value, label: "Vowel") : option
            }
            return options.isEmpty ? nil : ChoiceGroup(title: group.title, options: options)
        }
    }
}
