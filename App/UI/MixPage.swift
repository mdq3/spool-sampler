import SamplerCore
import SwiftUI

/// MIX page: the output and a strip per track (MIXER), or the settings of the shared reverb and
/// delay that the strips' sends feed.
struct MixPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.mixTab {
        case .mixer:
            VStack(spacing: 8) {
                KnobGrid(params: MixTab.outputParams)
                Mixer()
            }
        case .buses:
            VStack(alignment: .leading, spacing: 20) {
                bus("REVERB", MixTab.reverbParams)
                bus("DELAY", MixTab.delayParams)
            }
        }
    }

    private func bus(_ title: String, _ params: [SCParamID]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.mono(10, weight: .bold))
                .tracking(2)
                .foregroundStyle(Theme.dim)
            KnobGrid(params: params)
        }
    }
}

/// MIX page tabs: MIXER · REVERB / DELAY.
struct MixTabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach(MixTab.allCases) { tab in
                let selected = model.mixTab == tab
                Button {
                    model.mixTab = tab
                } label: {
                    Text(tab.title)
                        .font(Theme.mono(10, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(selected ? Theme.text : Theme.dim)
                        .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
