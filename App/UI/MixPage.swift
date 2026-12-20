import SamplerCore
import SwiftUI

/// MIX page: a strip per track plus the output strip (MIXER), the selected track's EQ (EQ), the shared delay as a pad
/// for TIME and FEEDBACK (`EchoPad`) over its other knobs and a row of per-track send knobs (DELAY), the shared reverb as a room with each track's send as a pin in it
/// (REVERB, `ReverbRoom`), or the tempo clock and metronome (CLOCK).
struct MixPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.nav.mixTab {
        case .mixer:
            Mixer()
        case .eq:
            EQPanel()
        case .delay:
            // The pad filling the space above the knobs and the send dials, as the reverb's room does.
            VStack(alignment: .leading, spacing: 14) {
                EchoPad()
                    .frame(minHeight: 200, maxHeight: .infinity)
                KnobGrid(params: MixTab.delayParams)
                SendRow(param: SC_P_SEND_DELAY)
            }
            .containerRelativeFrame(.vertical) { length, _ in
                max(440, length - 16) // less the page's padding above (4) and below (12) in the tray's scroll view
            }
        case .reverb:
            // The knobs at the bottom of the tray, the room filling the space above them (at least 260 points: on a
            // short screen the tray scrolls instead).
            VStack(alignment: .leading, spacing: 14) {
                ReverbRoom()
                    .frame(minHeight: 260, maxHeight: .infinity)
                KnobGrid(params: MixTab.reverbParams)
            }
            .containerRelativeFrame(.vertical) { length, _ in
                max(440, length - 16) // less the page's padding above (4) and below (12) in the tray's scroll view
            }
        case .clock:
            KnobGrid(params: MixTab.clockParams)
        }
    }
}

/// One send knob per track (T1…T4, in the track's colour), lined up with the knob grid's columns.
private struct SendRow: View {
    @Environment(AppModel.self) private var model
    let param: SCParamID

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { t in
                ParamControl(param: param, track: t, label: "T\(t + 1) SEND")
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Track \(t + 1) \(model.spec(param).name)")
            }
        }
    }
}

/// MIX page tabs, in signal order: MIXER · EQ (narrow) · DELAY · REVERB, then CLOCK as a small metronome button on the right.
struct MixTabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach([MixTab.mixer, .eq, .delay, .reverb]) { tab in
                SegmentButton(selected: model.nav.mixTab == tab) { model.nav.mixTab = tab } label: {
                    Text(tab.title)
                        .font(Theme.Fonts.button)
                }
                .frame(maxWidth: tab == .eq ? 56 : .infinity)
                .frame(height: 34)
            }
            SegmentButton(selected: model.nav.mixTab == .clock) { model.nav.mixTab = .clock } label: {
                Image(systemName: "metronome")
                    .font(Theme.Fonts.icon)
            }
            .frame(width: 40, height: 34)
            .accessibilityLabel("Clock")
        }
    }
}
