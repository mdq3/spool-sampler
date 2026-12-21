import SamplerCore

/// Device pages, in signal-flow order: TAPE (always running) → MODE, the source that
/// reads it (Loop, Chop or Grain, picked from the mode row on that page) → FX (the track's insert
/// chain, in the order the track runs it) → mod. MIX holds the master output, a mixer strip (level,
/// pan, drive) per track, and the shared delay and reverb with each track's send to them.
enum Page: String, CaseIterable, Identifiable {
    case tape
    case source
    case fx
    case mod
    case master

    var id: String { rawValue }

    func title(mode: SCPlayMode) -> String {
        switch self {
        case .tape: "TAPE"
        case .source: "MODE"
        case .fx: "FX"
        case .mod: "LFO"
        case .master: "MIX"
        }
    }

    /// The page's controls: knob grids, one per section, each under its title if it has one (TAPE's
    /// PLAYBACK / RECORDING); the FX page draws its titled sections as a rail of effects instead. `envTrigger`: the
    /// LFO page's slot is an envelope with that trigger; `seqTrigger`: a sequence with that one (both nil: an LFO).
    func sections(mode: SCPlayMode, modSlot: Int, envTrigger: SCEnvTrigger? = nil,
                  seqTrigger: SCEnvTrigger? = nil) -> [ParamSection] {
        switch self {
        case .tape:
            // START/END are set with the waveform calipers (still modulatable); SCRUB with the
            // waveform's SCRUB button. DUB FEEDBACK is left off for now and stays at its default.
            // SYNC (when PLAY / retrigger land) and BARS (how long a new take is) are the track's own; the untitled
            // last section is global (how recording from the mic deals with the speaker's playback, for every track).
            // KEEP PITCH sits by SPEED: it makes SPEED change the timing only. SNAP CALIPER snaps the waveform calipers to
            // its beat lines.
            [ParamSection("PLAYBACK", [SC_P_SPEED, SC_P_KEEP_PITCH, SC_P_BRAKE, SC_P_SNAP_CALIPER, SC_P_LAUNCH]),
             ParamSection("RECORDING", [SC_P_REC_SOURCE, SC_P_REC_BARS]),
             ParamSection([SC_G_REC_ECHO_CANCEL, SC_G_REC_DUCK_ON, SC_G_REC_DUCK])]
        case .source:
            switch mode {
            case SC_MODE_CHOP:
                [ParamSection([SC_P_SLICES, SC_P_ATTACK, SC_P_GATE, SC_P_CHANCE, SC_P_ORDER])]
            case SC_MODE_GRAIN:
                // Rows: where grains read and at what pitch, each with its random spread; each grain's own form
                // (SIZE, SHAPE, the chance it plays backwards, its pan spread); then their timing: DENSITY and its SYNC
                // (Free: grains a second; Tempo: DENSITY picks a note value, `AppModel.shownParam`).
                [ParamSection([SC_P_GRAIN_POS, SC_P_GRAIN_SPRAY, SC_P_GRAIN_PITCH, SC_P_GRAIN_PITCH_SPRAY,
                               SC_P_GRAIN_SIZE, SC_P_GRAIN_SHAPE, SC_P_GRAIN_REVERSE, SC_P_GRAIN_SPREAD,
                               SC_P_GRAIN_DENSITY, SC_P_GRAIN_SYNC])]
            default:
                // Rows: the tape's character and BOUNCE / the second read head (switch, offset, level).
                [ParamSection([SC_P_WOW, SC_P_FLUTTER, SC_P_HISS, SC_P_BOUNCE,
                               SC_P_HEAD2, SC_P_HEAD2_OFFSET, SC_P_HEAD2_LEVEL])]
            }
        case .fx:
            // Drawn by FXChain (a reorderable rail, one effect at a time, its ON switch by its title); listed
            // here per effect so the LFO destination list can group them.
            SCInsert.all.map { ParamSection($0.title, [$0.onParam] + $0.params + [$0.mixParam]) }
        case .mod:
            [ParamSection(Self.modParams(slot: modSlot, envTrigger: envTrigger, seqTrigger: seqTrigger))]
        case .master:
            // Drawn by MixPage; the shared delay and reverb settings aren't modulatable.
            []
        }
    }
}

extension Page {
    /// An LFO slot's controls. Rows: TYPE, what it is (an LFO's SHAPE, an envelope's or sequence's TRIGGER), DEST and
    /// ON; then an LFO's RATE, DEPTH and SYNC, an envelope's ATTACK, DECAY and DEPTH, or a sequence's DEPTH and GLIDE,
    /// with what the trigger listens to (Level, Input: THRESH; Clock: the note value; Slice: the track's SLICES, the
    /// same as on the Chop page; Loop: nothing). An envelope on Level or Input also has
    /// RESPOND TO: a rise through THRESH, or the loudness (DECAY reads RELEASE then, `AppModel.caption`). A sequence's steps are drawn on its step editor, below.
    static func modParams(slot: Int, envTrigger: SCEnvTrigger?, seqTrigger: SCEnvTrigger? = nil) -> [SCParamID] {
        func f(_ field: SCModField) -> SCParamID { sc_mod_param(Int32(slot), field) }
        func listens(_ trigger: SCEnvTrigger) -> [SCParamID] {
            switch trigger {
            case SC_ENV_LEVEL, SC_ENV_INPUT: [f(SC_MOD_THRESH)]
            case SC_ENV_CLOCK: [f(SC_MOD_NOTE)]
            case SC_ENV_SLICE: [SC_P_SLICES]
            default: []
            }
        }
        if let seqTrigger {
            return [f(SC_MOD_TYPE), f(SC_MOD_SEQ_TRIGGER), f(SC_MOD_DEST), f(SC_MOD_ON),
                    f(SC_MOD_DEPTH), f(SC_MOD_GLIDE)] + listens(seqTrigger)
        }
        guard let envTrigger else {
            return [f(SC_MOD_TYPE), f(SC_MOD_SHAPE), f(SC_MOD_DEST), f(SC_MOD_ON),
                    f(SC_MOD_RATE), f(SC_MOD_DEPTH), f(SC_MOD_SYNC)]
        }
        return [f(SC_MOD_TYPE), f(SC_MOD_TRIGGER), f(SC_MOD_DEST), f(SC_MOD_ON),
                f(SC_MOD_ATTACK), f(SC_MOD_DECAY), f(SC_MOD_ENV_DEPTH)] + listens(envTrigger)
            + ([SC_ENV_LEVEL, SC_ENV_INPUT].contains(envTrigger) ? [f(SC_MOD_RESPONSE)] : [])
    }

    /// Whether the page's tray stands tall (up to just under the track pads) rather than half the screen.
    var tallTray: Bool { self == .master }

    /// SF Symbol for the page's tab (MODE and LFO draw their own icons instead).
    var systemImage: String {
        switch self {
        case .tape: "recordingtape"
        case .source: "waveform"
        case .fx: "camera.filters"
        case .mod: "waveform.path"
        case .master: "slider.vertical.3"
        }
    }

    /// Grid columns (of 4) a control takes on a plain knob page. Wide choice params become split
    /// buttons, so every option is big enough to hit while performing: REC SOURCE and LFO SYNC
    /// are two dials wide (so are the Free / Tempo SYNCs of DENSITY and delay TIME), SLICE PLAYBACK a full row. Off/On switches take one, like a dial.
    static func columnSpan(_ id: SCParamID) -> Int {
        if id == SC_P_ORDER { return 4 }
        if id == SC_P_REC_SOURCE || id == SC_G_CLICK || id == SC_P_LAUNCH || id == SC_P_PITCH_DIRECTION || id == SC_P_FILTER_TYPE || isModField(id, SC_MOD_SYNC)
            || isModField(id, SC_MOD_RESPONSE)
            || id == SC_P_GRAIN_SYNC || id == SC_G_DELAY_SYNC {
            return 2
        }
        return 1
    }

    /// Each track's mixer strip on the MIX page, top to bottom.
    static let mixerParams: [SCParamID] = [SC_P_LEVEL, SC_P_PAN]
}

/// The MIX page's tabs, in signal order: the track mixer, the selected track's EQ, then the shared (all-track) delay
/// and reverb, a tab each with every track's send to it, then the tempo clock and metronome (a small icon tab, also opened
/// by the tempo pad).
enum MixTab: String, CaseIterable, Identifiable {
    case mixer, eq, delay, reverb, clock

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mixer: "MIXER"
        case .eq: "EQ"
        case .delay: "DELAY"
        case .reverb: "REVERB"
        case .clock: "CLOCK"
        }
    }

    /// CLOCK tab: tempo, time signature, the click's level and pitch, then CLICK (off, while recording, always;
    /// on, recording is counted in a bar). Each track's SYNC and BARS are on its TAPE page.
    static let clockParams: [SCParamID] = [SC_G_TEMPO, SC_G_METER, SC_G_CLICK_LEVEL, SC_G_CLICK_PITCH, SC_G_CLICK]

    /// The reverb's knobs, under its room (`ReverbRoom`), which draws SIZE, DECAY and DAMP and whose pins are the sends:
    /// the room and its RETURN, then the shimmer and its settings in a row of their own.
    static let reverbParams: [SCParamID] = [SC_G_REVERB_SIZE, SC_G_REVERB_DECAY, SC_G_REVERB_DAMP, SC_G_REVERB_LEVEL,
                                            SC_G_SHIMMER, SC_G_SHIMMER_TONE, SC_G_SHIMMER_INTERVAL, SC_G_SHIMMER_DETUNE]
    /// The delay's knobs, under its pad (`EchoPad`), which sets TIME and FEEDBACK: SYNC first (it decides whether the
    /// pad picks a note value or ms), then the sound of the repeats.
    static let delayParams: [SCParamID] = [SC_G_DELAY_SYNC, SC_G_DELAY_TONE, SC_G_DELAY_LEVEL, SC_G_DELAY_WIDTH,
                                           SC_G_DELAY_REVERSE]
}

/// The insert effects of a track's chain (FX page).
extension SCInsert: @retroactive Identifiable {
    static let all: [SCInsert] = (0..<Int(SC_NUM_INSERTS)).map { SCInsert(rawValue: UInt32($0)) }

    public var id: UInt32 { rawValue }

    /// Everything the UI knows about an effect, in one place: a new insert needs its own case here (an unknown one
    /// stops the app rather than passing for another).
    private struct Info {
        /// What projects save it as in the chain: never changes, unlike the title.
        let key: String
        let title: String
        /// The effect's own settings; MIX is apart.
        let params: [SCParamID]
        let on: SCParamID
        let mix: SCParamID
    }

    private var info: Info {
        switch self {
        case SC_FX_CRUSH:
            Info(key: "crush", title: "BITCRUSH", params: [SC_P_CRUSH_BITS, SC_P_CRUSH_RATE], on: SC_P_CRUSH_ON, mix: SC_P_CRUSH_MIX)
        case SC_FX_RING:
            Info(key: "ring", title: "RINGMOD", params: [SC_P_RING_FREQ], on: SC_P_RING_ON, mix: SC_P_RING_MIX)
        case SC_FX_PITCH:
            Info(key: "pitch", title: "PITCH", params: [SC_P_PITCH_SHIFT, SC_P_PITCH_INTERVAL, SC_P_PITCH_DIRECTION, SC_P_PITCH_DOUBLE],
                 on: SC_P_PITCH_ON, mix: SC_P_PITCH_MIX)
        case SC_FX_PHASER:
            Info(key: "phaser", title: "PHASER", params: [SC_P_PHASER_RATE, SC_P_PHASER_DEPTH, SC_P_PHASER_FEEDBACK],
                 on: SC_P_PHASER_ON, mix: SC_P_PHASER_MIX)
        case SC_FX_CHORUS:
            Info(key: "chorus", title: "CHORUS", params: [SC_P_CHORUS_RATE, SC_P_CHORUS_DEPTH], on: SC_P_CHORUS_ON, mix: SC_P_CHORUS_MIX)
        case SC_FX_FILTER:
            // KEY's control also sets ROOT (`KeySelector`). KEY is the comb's, SIZE the formant type's (`AppModel.shownParams`).
            Info(key: "filter", title: "FILTER", params: [SC_P_FILTER_TYPE, SC_P_FILTER, SC_P_RESONANCE, SC_P_FILTER_KEY,
                                                         SC_P_FILTER_SIZE],
                 on: SC_P_FILTER_ON, mix: SC_P_FILTER_MIX)
        case SC_FX_COMP:
            // What it listens to and, keyed by the clock, how often; then the curve, its speeds and MAKEUP (MIX beside it).
            Info(key: "comp", title: "COMPRESSOR", params: [SC_P_COMP_KEY, SC_P_COMP_NOTE, SC_P_COMP_THRESH, SC_P_COMP_RATIO,
                                               SC_P_COMP_ATTACK, SC_P_COMP_RELEASE, SC_P_COMP_MAKEUP],
                 on: SC_P_COMP_ON, mix: SC_P_COMP_MIX)
        case SC_FX_DIST:
            // The shaper, how hard it's driven and its offset (MIX beside BIAS).
            Info(key: "dist", title: "DISTORTION", params: [SC_P_DIST_TYPE, SC_P_DIST_DRIVE, SC_P_DIST_BIAS],
                 on: SC_P_DIST_ON, mix: SC_P_DIST_MIX)
        default:
            preconditionFailure("SCInsert \(rawValue) has no entry in SCInsert.info")
        }
    }

    var title: String { info.title }

    /// Its name in a saved project's chain (`ProjectData.Track.fxChain`).
    var key: String { info.key }

    /// The name on its rail block, where a long one wouldn't fit beside OFF.
    var shortTitle: String {
        switch self {
        case SC_FX_COMP: "COMP"
        case SC_FX_DIST: "DISTORT"
        default: title
        }
    }

    /// The effect's own settings; every effect also has a MIX (`mixParam`), shown apart.
    var params: [SCParamID] { info.params }

    /// The FX panel's grid with three or more settings: its cells (`cells`) then MIX, two to a row, except that a wide
    /// control (`Page.columnSpan` > 1) takes a row of its own. The grid is the same whatever is shown: a setting its
    /// current type or key doesn't use (`AppModel.shownParams`) leaves its cell empty, so nothing moves when it comes
    /// and goes.
    var rows: [[SCParamID]] {
        var rows: [[SCParamID]] = []
        var row: [SCParamID] = []
        for p in cells + [mixParam] {
            if Page.columnSpan(p) > 1 {
                if !row.isEmpty { rows.append(row); row = [] }
                rows.append([p])
            } else {
                row.append(p)
                if row.count == 2 { rows.append(row); row = [] }
            }
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    /// The panel's cells, each named by its first setting: one per setting, but settings that are never shown together
    /// share one (`alternatives`).
    var cells: [SCParamID] { params.filter { $0 != SC_P_FILTER_SIZE } }

    /// The settings that take turns in a cell: the filter's KEY (comb) and SIZE (formant).
    static func alternatives(_ cell: SCParamID) -> [SCParamID] {
        cell == SC_P_FILTER_KEY ? [SC_P_FILTER_KEY, SC_P_FILTER_SIZE] : [cell]
    }

    /// Bypasses the effect without touching its settings.
    var onParam: SCParamID { info.on }

    /// The effect a param belongs to (its ON switch, a setting, MIX, or the comb's ROOT).
    static func containing(_ p: SCParamID) -> SCInsert? {
        if p == SC_P_FILTER_ROOT { return SC_FX_FILTER }
        return all.first { $0.onParam == p || $0.mixParam == p || $0.params.contains(p) }
    }

    /// Dry → wet.
    var mixParam: SCParamID { info.mix }
}

struct ParamSection: Identifiable {
    let title: String?
    let params: [SCParamID]

    init(_ title: String, _ params: [SCParamID]) {
        self.title = title
        self.params = params
    }

    init(_ params: [SCParamID]) {
        title = nil
        self.params = params
    }

    var id: String { title ?? params.first.map { "\($0.rawValue)" } ?? "" }
}

extension SCPlayMode {
    static let all: [SCPlayMode] = [SC_MODE_LOOP, SC_MODE_CHOP, SC_MODE_GRAIN]

    var title: String {
        switch self {
        case SC_MODE_CHOP: "SLICE"
        case SC_MODE_GRAIN: "GRAIN"
        default: "LOOP"
        }
    }

    /// Template icon in Assets.xcassets: a looping arrow, a waveform split by slice markers, scattered grains.
    var iconName: String {
        switch self {
        case SC_MODE_CHOP: "ModeChop"
        case SC_MODE_GRAIN: "ModeGrain"
        default: "ModeLoop"
        }
    }
}

/// A titled group of options in a choice dropdown (`title == nil`: no header).
struct ChoiceGroup: Identifiable, Sendable {
    struct Option: Sendable {
        let value: Int
        let label: String
    }

    let title: String?
    let options: [Option]

    var id: String { title ?? "" }
}

extension Page {
    /// LFO destinations grouped by the page section each param sits on, in page order, so the
    /// dropdown can say what a param belongs to. Inside a group the section name is dropped from
    /// the label ("Delay Send" under DELAY reads "Send"). Only the given source mode's params are
    /// listed (a GRAIN track offers no SLICE settings); `nil` lists every mode's. Given the LFO `slot`
    /// the list is for, that LFO's own RATE and DEPTHs are left out: an LFO has one destination, so
    /// aimed at itself it would move nothing you can hear.
    static func modDestGroups(mode: SCPlayMode?, slot: Int? = nil) -> [ChoiceGroup] {
        let groups = modDestGroupsByMode[mode?.rawValue ?? UInt32.max] ?? []
        guard let slot else { return groups }
        let own = Set(modDestFields.compactMap { field -> Int? in
            let p = sc_mod_param(Int32(slot), field)
            return (1...max(1, Int(sc_mod_dest_count()))).first { sc_mod_dest_param(Int32($0)) == p }
        })
        return groups.compactMap { group in
            let options = group.options.filter { !own.contains($0.value) }
            return options.isEmpty ? nil : ChoiceGroup(title: group.title, options: options)
        }
    }

    private static let modDestGroupsByMode: [UInt32: [ChoiceGroup]] = {
        var byMode: [UInt32: [ChoiceGroup]] = [UInt32.max: buildModDestGroups(modes: SCPlayMode.all)]
        for mode in SCPlayMode.all { byMode[mode.rawValue] = buildModDestGroups(modes: [mode]) }
        return byMode
    }()

    private static func buildModDestGroups(modes sourceModes: [SCPlayMode]) -> [ChoiceGroup] {
        let dests = Array(stride(from: 1, through: Int(sc_mod_dest_count()), by: 1))
        var destIndex: [UInt32: Int] = [:]
        for i in dests { destIndex[sc_mod_dest_param(Int32(i)).rawValue] = i }
        var placed = Set<Int>()
        var groups: [ChoiceGroup] = []
        // Other modes' source params are left out (marked placed, so they don't land under OTHER either).
        for mode in SCPlayMode.all where !sourceModes.contains(mode) {
            for section in Page.source.sections(mode: mode, modSlot: 0) {
                for p in section.params { if let i = destIndex[p.rawValue] { placed.insert(i) } }
            }
        }

        func add(_ title: String, _ params: [SCParamID]) {
            let options: [ChoiceGroup.Option] = params.compactMap { p in
                guard let i = destIndex[p.rawValue], placed.insert(i).inserted else { return nil }
                return .init(value: i, label: destLabels[p.rawValue] ?? groupLabel(ParamSpec(p).name, in: title))
            }
            guard !options.isEmpty else { return }
            if let k = groups.firstIndex(where: { $0.title == title }) {
                groups[k] = ChoiceGroup(title: title, options: groups[k].options + options)
            } else {
                groups.append(ChoiceGroup(title: title, options: options))
            }
        }

        for page in Page.allCases where page != .mod {
            let modes: [SCPlayMode] = page == .source ? sourceModes : [SC_MODE_LOOP]
            for mode in modes {
                for section in page.sections(mode: mode, modSlot: 0) {
                    // FX params are grouped under their effect; source params under their mode (CHOP, GRAIN), not
                    // the tab name; others under the tab name (TAPE, not PLAYBACK).
                    let title = page == .fx ? section.title : nil
                    add(title ?? (page == .source ? mode.title : page.title(mode: mode)), section.params)
                }
            }
            // START/END are set on the waveform, not the tape knobs.
            if page == .tape { add(page.title(mode: SC_MODE_LOOP), [SC_P_START, SC_P_END]) }
            // The per-track mixer strips and sends live on the MIX page; keep them after the source.
            if page == .source {
                add("MIX", Page.mixerParams)
                add("REVERB", [SC_P_SEND_REVERB])
                add("DELAY", [SC_P_SEND_DELAY])
            }
        }
        // Other slots' rate, depth, envelope depth and glide ("LFO 2 Rate" reads "2 Rate" under LFO); the model keeps
        // only those of each slot's type (`AppModel.modDestGroups`).
        add("LFO", (0..<Int32(SC_NUM_MODS)).flatMap { m in modDestFields.map { sc_mod_param(m, $0) } })
        // The EQ last: many settings, reached for least.
        add("EQ", EQBand.all.flatMap(\.params))
        // Anything modulatable that isn't on a page yet.
        add("OTHER", dests.filter { !placed.contains($0) }.map { sc_mod_dest_param(Int32($0)) })
        return groups
    }

    /// Labels under a group that its title makes plain: the formant filter's SIZE under FILTER.
    private static let destLabels: [UInt32: String] = [SC_P_FILTER_SIZE.rawValue: "Size"]

    private static func groupLabel(_ name: String, in title: String) -> String {
        let prefix = title + " "
        guard name.uppercased().hasPrefix(prefix.uppercased()), name.count > prefix.count else { return name }
        return String(name.dropFirst(prefix.count))
    }

    static func isModDestParam(_ id: SCParamID) -> Bool { isModField(id, SC_MOD_DEST) }

    /// A slot's own settings that other slots can aim at.
    static let modDestFields = [SC_MOD_RATE, SC_MOD_DEPTH, SC_MOD_ENV_DEPTH, SC_MOD_GLIDE]

    /// Which of those a slot of a type uses: an LFO its RATE and DEPTH, an envelope its own DEPTH, a sequence its DEPTH
    /// and GLIDE.
    static func modDestFields(type: SCModType) -> [SCModField] {
        switch type {
        case SC_MOD_TYPE_ENV: [SC_MOD_ENV_DEPTH]
        case SC_MOD_TYPE_SEQ: [SC_MOD_DEPTH, SC_MOD_GLIDE]
        default: [SC_MOD_RATE, SC_MOD_DEPTH]
        }
    }

    /// The LFO slot a param belongs to, if it is one of an LFO's fields.
    static func modSlot(of id: SCParamID) -> Int? {
        let first = Int(SC_P_MOD1_SHAPE.rawValue), raw = Int(id.rawValue)
        guard raw >= first, raw < first + Int(SC_NUM_MODS) * Int(SC_MOD_FIELDS) else { return nil }
        return (raw - first) / Int(SC_MOD_FIELDS)
    }

    /// Whether `id` is the given field (shape, sync, dest…) of any of the LFOs.
    static func isModField(_ id: SCParamID, _ field: SCModField) -> Bool {
        let first = Int(SC_P_MOD1_SHAPE.rawValue), raw = Int(id.rawValue)
        guard raw >= first, raw < first + Int(SC_NUM_MODS) * Int(SC_MOD_FIELDS) else { return false }
        return (raw - first) % Int(SC_MOD_FIELDS) == Int(field.rawValue)
    }
}

/// The nodes of a track's EQ (opened from its mixer strip), left to right on its graph: the high pass, three bands
/// and the low pass.
enum EQBand: Int, CaseIterable, Identifiable {
    case highPass, band1, band2, band3, lowPass

    static let all = allCases
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .highPass: "HP"
        case .lowPass: "LP"
        default: "\(rawValue)"
        }
    }

    var freqParam: SCParamID {
        switch self {
        case .highPass: SC_P_EQ_HP_FREQ
        case .band1: SC_P_EQ_B1_FREQ
        case .band2: SC_P_EQ_B2_FREQ
        case .band3: SC_P_EQ_B3_FREQ
        case .lowPass: SC_P_EQ_LP_FREQ
        }
    }

    /// The gain a band's node is dragged up and down by (nil: the passes, whose node sets their resonance instead).
    var gainParam: SCParamID? {
        switch self {
        case .band1: SC_P_EQ_B1_GAIN
        case .band2: SC_P_EQ_B2_GAIN
        case .band3: SC_P_EQ_B3_GAIN
        default: nil
        }
    }

    var qParam: SCParamID? {
        switch self {
        case .highPass: SC_P_EQ_HP_Q
        case .band1: SC_P_EQ_B1_Q
        case .band2: SC_P_EQ_B2_Q
        case .band3: SC_P_EQ_B3_Q
        case .lowPass: SC_P_EQ_LP_Q
        }
    }

    var isPass: Bool { self == .highPass || self == .lowPass }

    /// SHELF: off is a bell, on a shelf (the outer bands only).
    var shapeParam: SCParamID? {
        switch self {
        case .band1: SC_P_EQ_B1_SHAPE
        case .band3: SC_P_EQ_B3_SHAPE
        default: nil
        }
    }

    /// 12 or 24 dB/oct (the passes only).
    var slopeParam: SCParamID? {
        switch self {
        case .highPass: SC_P_EQ_HP_SLOPE
        case .lowPass: SC_P_EQ_LP_SLOPE
        default: nil
        }
    }

    /// The node's settings, as shown under the graph.
    var params: [SCParamID] { [freqParam] + [gainParam, qParam, shapeParam, slopeParam].compactMap { $0 } }

    /// The band a param belongs to.
    static func containing(_ p: SCParamID) -> EQBand? { all.first { $0.params.contains(p) } }
}
