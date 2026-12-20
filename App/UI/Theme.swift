import SamplerCore
import SwiftUI

enum Theme {
    // "Quiet chrome": neutral controls (apricot on petrol in dark mode, ink in light mode); track colours appear
    // only where they carry meaning (the audio itself, and which knobs belong to the selected track).
    // Every colour has a light and a dark value and follows the system appearance.
    static let background = dyn(light: 0xF3F1ED, dark: 0x0F1617)
    static let bar = dyn(light: 0xE9E6E1, dark: 0x141D1E)
    static let panel = dyn(light: 0xFFFFFF, dark: 0x1A2526)
    static let panelHi = dyn(light: 0xE4E0DA, dark: 0x233031)
    static let line = dyn(light: 0xD3CFC8, dark: 0x344446)
    /// Dividing rules (`Rule`): between the transport rows, between the FX rail and its settings.
    static let rule = dyn(light: 0xD3CFC8, dark: 0x1E2A2B)
    static let ruleThickness: CGFloat = 1
    static let dim = dyn(light: 0x6F6B65, dark: 0x85999A)
    /// Primary text and marks drawn over panels (playhead, mod dots).
    static let text = dyn(light: 0x1C1A18, dark: 0xE5EDEC)
    static let record = dyn(light: 0xD63C41, dark: 0xE5484D)
    /// Selection and chrome.
    static let ui = dyn(light: 0x736C64, dark: 0xE0AE84)
    /// Parameters shared by all tracks.
    static let global = dyn(light: 0x736C64, dark: 0xE0AE84)
    /// Text and icons on a lit (filled) control.
    static let onAccent = dyn(light: 0xFFFFFF, dark: 0x24160C)
    /// Selected track pad and selected segment (mode, LFO slot). Dark: a lighter petrol fill. Light: a
    /// warm sand block, deep enough to stand out from the tray as well as the page.
    static let padSelected = dyn(light: 0xD3C1A4, dark: 0x25393B)
    static let selectedControl = dyn(light: 0xD3C1A4, dark: 0x233536)
    /// Lit PLAY and the shown page's tab: deep sand with dark text in light mode, apricot with dark text in dark mode.
    static let transportLit = dyn(light: 0xD3C1A4, dark: 0xD49D72)
    static let onTransportLit = dyn(light: 0x1C1A18, dark: 0x24160C)
    /// Meter track and scope baseline inside the selected pad: lighter than the sand fill so they
    /// don't disappear into it.
    static let padSelectedTrack = dyn(light: 0xF6F2EC, dark: 0x38504F)
    /// Scope baseline inside the selected pad: a darker sand, so it reads as a quiet line on the fill.
    static let padSelectedBaseline = dyn(light: 0xBFAE90, dark: 0x38504F)
    /// Tape heads and position markers on the waveform.
    static let playhead = dyn(light: 0x736C64, dark: 0xF0DCC8)
    /// CPU meter nearing its limit (ochre), and at it (rust).
    static let cpuWarn = dyn(light: 0xB8862B, dark: 0xD9A441)
    static let cpuHot = dyn(light: 0xB5532E, dark: 0xD9693F)
    /// A track's tempo badge when it is off the clock (tempo or bars): earthy ochre, dark text.
    static let syncWarn = dyn(light: 0xD9B36A, dark: 0xC9A05A)
    static let onSyncWarn = dyn(light: 0x1C1A18, dark: 0x24160C)
    /// Fader caps.
    static let thumb = dyn(light: 0xFFFFFF, dark: 0xAFC0BF)

    /// Outlines drawn in space (the reverb room's wireframe): its near edges, and the ones behind it.
    static let wire = dyn(light: 0x857F77, dark: 0xAFC0BF)
    static let wireHidden = dyn(light: 0xBCB6AD, dark: 0x344446)
    /// The reverb spectrogram's ridges, across the frequencies: lows to highs, warm earth to cool slate.
    static let spectrum: [Color] = [
        dyn(light: 0xB8563A, dark: 0xE08A68), // terracotta / apricot
        dyn(light: 0xC4922E, dark: 0xE0B866), // ochre / gold
        dyn(light: 0x6E9A5E, dark: 0x8DBA88), // sage
        dyn(light: 0x4F7AA6, dark: 0x82A9D0), // slate blue
    ]
    static let tracks: [Color] = [
        dyn(light: 0xDCC25E, dark: 0xDCC25E), // yellow
        dyn(light: 0x6A93CB, dark: 0x3C6CAC), // steel blue
        dyn(light: 0xCC7493, dark: 0xB04E8A), // rose (a cooler berry in dark mode)
        dyn(light: 0x5AA67C, dark: 0x4F8F4C), // sage green (a deeper green in dark mode, apart from the petrol and the yellow)
    ]

    /// A track's colour inside its selected pad (scope trace and meter). The yellow is as light as the sand
    /// fill and disappears into it, so on the sand it deepens to ochre; the others read well as they are.
    static func trackOnSelectedPad(_ index: Int) -> Color {
        index == 0 ? dyn(light: 0x9A7A12, dark: 0xDCC25E) : tracks[index]
    }

    private static func dyn(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? uiColor(dark) : uiColor(light) })
    }

    private static func uiColor(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Corner radii by what is rounded, so blocks of the same kind match.
    enum Radius {
        /// Tiny badges and lit bits inside a control (tempo badge, mute fill, waveform markers).
        static let tag: CGFloat = 3
        /// The mixer strip's small buttons and meters.
        static let small: CGFloat = 5
        /// Segments and choice cells.
        static let control: CGFloat = 6
        /// Track pads, header pills, choice boxes.
        static let block: CGFloat = 8
        /// Large panels: the waveform, the EQ graph, transport buttons.
        static let panel: CGFloat = 10
        /// The projects sheet's cards.
        static let card: CGFloat = 14
        /// The shown page's tab.
        static let pill: CGFloat = 18
    }

    /// Text styles by role (all monospaced but `icon`).
    enum Fonts {
        /// Segment and button titles.
        static let button = mono(10, weight: .semibold)
        /// The name under a knob, switch or choice.
        static let label = mono(9, weight: .semibold)
        /// Values and readouts: a knob's value, times on the waveform.
        static let value = mono(10)
        /// Track names and panel titles.
        static let title = mono(13, weight: .bold)
        /// Page tabs, EQ band names, mute / solo.
        static let tab = mono(11, weight: .bold)
        /// Effect names on the FX rail, waveform tags.
        static let strong = mono(9, weight: .bold)
        /// Secondary lines under a title.
        static let small = mono(9)
        /// Tiny badges: CPU, tempo, a mixer button's letter.
        static let tag = mono(8, weight: .bold)
        /// Graph axes and the smallest captions.
        static let axis = mono(8)
        /// Icons in transport and MIX buttons.
        static let icon = Font.system(size: 14, weight: .semibold)
    }
}

/// A thin dividing line, the same everywhere: a horizontal one fills the width, a vertical one the height.
struct Rule: View {
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(Theme.rule)
            .frame(width: axis == .vertical ? Theme.ruleThickness : nil,
                   height: axis == .horizontal ? Theme.ruleThickness : nil)
    }
}
