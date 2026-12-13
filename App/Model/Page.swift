import SamplerCore

/// Device pages, S4-style, in signal-flow order: TAPE (always running) → MODE, the source that
/// reads it (Loop, Chop or Grain, picked from the mode row on that page) → fx (filter, the
/// delay/reverb sends, bitcrush, ringmod, phaser and chorus) → mod. MIX holds the master output,
/// all-track transport and a mixer strip (drive, level, pan) per track.
enum Page: String, CaseIterable, Identifiable {
    case tape
    case source
    case fx
    case mod
    case master

    var id: String { rawValue }

    /// MIX (`.master`) is the only page that doesn't belong to the selected track.
    var isGlobal: Bool { self == .master }

    func title(mode: SCPlayMode) -> String {
        switch self {
        case .tape: "TAPE"
        case .source: "MODE"
        case .fx: "FX"
        case .mod: "LFO"
        case .master: "MIX"
        }
    }

    /// The page's controls. Pages with one untitled section show a plain knob grid; pages with
    /// titled sections show one box per device, holding only the params that affect it.
    func sections(mode: SCPlayMode, modSlot: Int) -> [ParamSection] {
        switch self {
        case .tape:
            // START/END are set with the waveform calipers (still modulatable); SCRUB with the
            // waveform's SCRUB button. DUB FEEDBACK is left off for now and stays at its default.
            [ParamSection([SC_P_SPEED, SC_P_BRAKE, SC_P_REC_SOURCE])]
        case .source:
            switch mode {
            case SC_MODE_CHOP:
                [ParamSection([SC_P_SLICES, SC_P_ATTACK, SC_P_GATE, SC_P_CHANCE, SC_P_ORDER])]
            case SC_MODE_GRAIN:
                [ParamSection([SC_P_GRAIN_POS, SC_P_GRAIN_SIZE, SC_P_GRAIN_DENSITY, SC_P_GRAIN_SPRAY,
                               SC_P_GRAIN_PITCH, SC_P_GRAIN_SPREAD, SC_P_GRAIN_SCAN])]
            default:
                // Rows: the tape's character / the second read head (switch, offset, level) / BOUNCE.
                [ParamSection([SC_P_WOW, SC_P_FLUTTER, SC_P_HISS,
                               SC_P_HEAD2, SC_P_HEAD2_OFFSET, SC_P_HEAD2_LEVEL, SC_P_BOUNCE])]
            }
        case .fx:
            // Each effect's track send first, then its shared (all-track) settings.
            [ParamSection("FILTER", [SC_P_FILTER, SC_P_RESONANCE]),
             ParamSection("DELAY", [SC_P_SEND_DELAY, SC_G_DELAY_TIME, SC_G_DELAY_FEEDBACK,
                                    SC_G_DELAY_TONE, SC_G_DELAY_LEVEL]),
             ParamSection("REVERB", [SC_P_SEND_REVERB, SC_G_REVERB_DECAY, SC_G_REVERB_DAMP,
                                     SC_G_SHIMMER, SC_G_REVERB_LEVEL]),
             ParamSection("BITCRUSH", [SC_P_CRUSH_BITS, SC_P_CRUSH_RATE]),
             ParamSection("RINGMOD", [SC_P_RING_FREQ, SC_P_RING_MIX]),
             ParamSection("PHASER", [SC_P_PHASER_RATE, SC_P_PHASER_DEPTH, SC_P_PHASER_FEEDBACK, SC_P_PHASER_MIX]),
             ParamSection("CHORUS", [SC_P_CHORUS_RATE, SC_P_CHORUS_DEPTH, SC_P_CHORUS_MIX])]
        case .mod:
            [ParamSection([SC_MOD_SHAPE, SC_MOD_DEST, SC_MOD_RATE, SC_MOD_DEPTH, SC_MOD_SYNC]
                .map { sc_mod_param(Int32(modSlot), $0) })]
        case .master:
            [ParamSection("OUTPUT", [SC_G_MASTER, SC_G_MONITOR])]
        }
    }
}

extension Page {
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
    /// are two dials wide, chop ORDER a full row.
    static func columnSpan(_ id: SCParamID) -> Int {
        if id == SC_P_ORDER { return 4 }
        if id == SC_P_REC_SOURCE || id == SC_P_BOUNCE || id == SC_P_HEAD2 || isModField(id, SC_MOD_SYNC) { return 2 }
        return 1
    }

    /// Each track's mixer strip on the MIX page, top to bottom.
    static let mixerParams: [SCParamID] = [SC_P_DRIVE, SC_P_LEVEL, SC_P_PAN]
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
        case SC_MODE_CHOP: "CHOP"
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
    /// the label ("Delay Send" under DELAY reads "Send").
    static let modDestGroups: [ChoiceGroup] = {
        let dests = Array(stride(from: 1, through: Int(sc_mod_dest_count()), by: 1))
        var destIndex: [UInt32: Int] = [:]
        for i in dests { destIndex[sc_mod_dest_param(Int32(i)).rawValue] = i }
        var placed = Set<Int>()
        var groups = [ChoiceGroup(title: nil, options: [.init(value: 0, label: "None")])]

        func add(_ title: String, _ params: [SCParamID]) {
            let options: [ChoiceGroup.Option] = params.compactMap { p in
                guard let i = destIndex[p.rawValue], placed.insert(i).inserted else { return nil }
                return .init(value: i, label: groupLabel(ParamSpec(p).name, in: title))
            }
            guard !options.isEmpty else { return }
            if let k = groups.firstIndex(where: { $0.title == title }) {
                groups[k] = ChoiceGroup(title: title, options: groups[k].options + options)
            } else {
                groups.append(ChoiceGroup(title: title, options: options))
            }
        }

        for page in Page.allCases where page != .mod {
            let modes: [SCPlayMode] = page == .source ? SCPlayMode.all : [SC_MODE_LOOP]
            for mode in modes {
                for section in page.sections(mode: mode, modSlot: 0) {
                    // Source params are grouped under their mode (CHOP, GRAIN), not the tab name.
                    add(section.title ?? (page == .source ? mode.title : page.title(mode: mode)), section.params)
                }
            }
            // START/END are set on the waveform, not the tape knobs.
            if page == .tape { add(page.title(mode: SC_MODE_LOOP), [SC_P_START, SC_P_END]) }
            // The per-track mixer strips live on the MIX page; keep them after the source.
            if page == .source { add("MIX", Page.mixerParams) }
        }
        // Anything modulatable that isn't on a page yet.
        add("OTHER", dests.filter { !placed.contains($0) }.map { sc_mod_dest_param(Int32($0)) })
        return groups
    }()

    private static func groupLabel(_ name: String, in title: String) -> String {
        let prefix = title + " "
        guard name.uppercased().hasPrefix(prefix.uppercased()), name.count > prefix.count else { return name }
        return String(name.dropFirst(prefix.count))
    }

    static func isModDestParam(_ id: SCParamID) -> Bool { isModField(id, SC_MOD_DEST) }

    /// Whether `id` is the given field (shape, sync, dest…) of any of the LFOs.
    static func isModField(_ id: SCParamID, _ field: SCModField) -> Bool {
        let first = Int(SC_P_MOD1_SHAPE.rawValue), raw = Int(id.rawValue)
        guard raw >= first, raw < first + Int(SC_NUM_MODS) * Int(SC_MOD_FIELDS) else { return false }
        return (raw - first) % Int(SC_MOD_FIELDS) == Int(field.rawValue)
    }
}
