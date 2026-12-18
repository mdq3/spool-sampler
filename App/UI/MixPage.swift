import SamplerCore
import SwiftUI

/// MIX page: a strip per track plus the output strip (MIXER), the selected track's EQ (EQ), the shared reverb and delay, each
/// with its settings and a row of per-track send knobs (REVERB / DELAY), or the tempo clock and metronome (CLOCK).
struct MixPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.nav.mixTab {
        case .mixer:
            Mixer()
        case .eq:
            EQPanel()
        case .buses:
            VStack(alignment: .leading, spacing: 20) {
                bus("REVERB", MixTab.reverbParams, send: SC_P_SEND_REVERB)
                bus("DELAY", MixTab.delayParams, send: SC_P_SEND_DELAY)
            }
        case .clock:
            KnobGrid(params: MixTab.clockParams)
        }
    }

    private func bus(_ title: String, _ params: [SCParamID], send: SCParamID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.mono(10, weight: .bold))
                .tracking(2)
                .foregroundStyle(Theme.dim)
            KnobGrid(params: params)
            SendRow(param: send)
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

/// MIX page tabs, in signal order: MIXER · EQ (narrow) · REVERB / DELAY, then CLOCK as a small metronome button on the right.
struct MixTabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach([MixTab.mixer, .eq, .buses]) { tab in
                SegmentButton(selected: model.nav.mixTab == tab) { model.nav.mixTab = tab } label: {
                    Text(tab.title)
                        .font(Theme.mono(10, weight: .semibold))
                }
                .frame(maxWidth: tab == .eq ? 56 : .infinity)
                .frame(height: 34)
            }
            SegmentButton(selected: model.nav.mixTab == .clock) { model.nav.mixTab = .clock } label: {
                Image(systemName: "metronome")
                    .font(.system(size: 14, weight: .semibold))
            }
            .frame(width: 40, height: 34)
            .accessibilityLabel("Clock")
        }
    }
}
