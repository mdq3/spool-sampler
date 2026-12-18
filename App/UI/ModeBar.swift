import SamplerCore
import SwiftUI

/// Source mode selector, shown on the source page: LOOP · CHOP · GRAIN.
struct ModeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SCPlayMode.all, id: \.rawValue) { mode in
                SegmentButton(selected: model.mode == mode) { model.setMode(mode) } label: {
                    HStack(spacing: 6) {
                        Image(mode.iconName)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                        Text(mode.title)
                            .font(Theme.mono(10, weight: .semibold))
                    }
                }
                .frame(height: 34)
            }
        }
    }
}
