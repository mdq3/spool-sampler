import SamplerCore
import SwiftUI

/// MIX page: a strip per track plus the output strip (MIXER), the selected track's EQ (EQ), the shared reverb and delay, each
/// with its settings and a row of per-track send knobs (REVERB / DELAY), or the tempo clock and metronome (CLOCK).
struct MixPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.mixTab {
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
        let spec = model.spec(param)
        HStack(spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { t in
                let value = model.value(param, track: t)
                Knob(spec: spec,
                     value: value,
                     effective: model.effectiveValue(param, track: t),
                     accent: Theme.tracks[t],
                     label: "T\(t + 1) SEND",
                     valueText: model.display(param, value)) { model.set(param, $0, track: t) }
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Track \(t + 1) \(spec.name)")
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
                let selected = model.mixTab == tab
                Button {
                    model.mixTab = tab
                } label: {
                    Text(tab.title)
                        .font(Theme.mono(10, weight: .semibold))
                        .frame(maxWidth: tab == .eq ? 56 : .infinity, minHeight: 34)
                        .foregroundStyle(selected ? Theme.text : Theme.dim)
                        .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            let clock = model.mixTab == .clock
            Button {
                model.mixTab = .clock
            } label: {
                Image(systemName: "metronome")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 40, height: 34)
                    .foregroundStyle(clock ? Theme.text : Theme.dim)
                    .background(clock ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clock")
            .accessibilityAddTraits(clock ? .isSelected : [])
        }
    }
}
