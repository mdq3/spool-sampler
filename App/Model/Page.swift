import SamplerCore

/// Device pages, S4-style, in signal-flow order: the tape (always running) → the source that
/// reads it (Loop, Chop or Grain, picked from the mode row on that page) → tone → mod. FX is global.
enum Page: String, CaseIterable, Identifiable {
    case tape
    case source
    case tone
    case mod
    case fx

    var id: String { rawValue }

    /// The source tab is named after the track's current mode.
    func title(mode: SCPlayMode) -> String {
        switch self {
        case .tape: "TAPE"
        case .source: mode.title
        case .tone: "TONE"
        case .mod: "MOD"
        case .fx: "FX"
        }
    }

    func params(mode: SCPlayMode, modSlot: Int) -> [SCParamID] {
        switch self {
        case .tape:
            // START/END are set with the waveform calipers (still modulatable); SCRUB with the
            // waveform's SCRUB button.
            [SC_P_SPEED, SC_P_DUB_FEEDBACK, SC_P_WOBBLE, SC_P_BRAKE]
        case .source:
            switch mode {
            case SC_MODE_CHOP:
                [SC_P_SLICES, SC_P_PULSES, SC_P_ORDER, SC_P_GATE, SC_P_CHANCE, SC_P_SHIFT]
            case SC_MODE_GRAIN:
                [SC_P_GRAIN_POS, SC_P_GRAIN_SIZE, SC_P_GRAIN_DENSITY, SC_P_GRAIN_SPRAY,
                 SC_P_GRAIN_PITCH, SC_P_GRAIN_SPREAD, SC_P_GRAIN_SCAN]
            default:
                []
            }
        case .tone:
            [SC_P_FILTER, SC_P_RESONANCE, SC_P_DRIVE, SC_P_LEVEL, SC_P_PAN, SC_P_SEND_DELAY, SC_P_SEND_REVERB]
        case .mod:
            [SC_MOD_SHAPE, SC_MOD_RATE, SC_MOD_DEPTH, SC_MOD_SYNC, SC_MOD_DEST].map { sc_mod_param(Int32(modSlot), $0) }
        case .fx:
            [SC_G_DELAY_TIME, SC_G_DELAY_FEEDBACK, SC_G_DELAY_TONE, SC_G_DELAY_LEVEL,
             SC_G_REVERB_DECAY, SC_G_REVERB_DAMP, SC_G_SHIMMER, SC_G_REVERB_LEVEL,
             SC_G_FREEZE_LEVEL, SC_G_MONITOR, SC_G_MASTER]
        }
    }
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

    /// Template icon in Assets.xcassets: reel-to-reel tape, a slanted-cut strip, scattered grains.
    var iconName: String {
        switch self {
        case SC_MODE_CHOP: "ModeChop"
        case SC_MODE_GRAIN: "ModeGrain"
        default: "ModeLoop"
        }
    }
}
