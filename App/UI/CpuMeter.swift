import SwiftUI

/// Header meter: how much of each audio buffer's time rendering takes (see sc_cpu_load), smoothed, as a bar turning
/// ochre then rust as it nears the point where audio breaks up. The model also keeps the peak, the worst buffer and
/// the dropouts (`AppModel.cpuPeak`, `cpuWorst`, `dropouts`), not shown here.
struct CpuMeter: View {
    @Environment(AppModel.self) private var model

    static let warn = 60, hot = 80

    static func color(_ percent: Int) -> Color {
        percent >= hot ? Theme.cpuHot : percent >= warn ? Theme.cpuWarn : Theme.ui
    }

    var body: some View {
        VStack(spacing: 4) {
            Text("CPU")
                .font(Theme.mono(8, weight: .bold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
            bar
        }
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU load \(model.cpuLoad) percent")
    }

    private var bar: some View {
        let load = min(max(model.cpuLoad, 0), 100)
        return BarMeter(fraction: Double(load) / 100, fill: Self.color(load), track: Theme.panelHi, minFill: 3)
            .frame(width: 28, height: 5)
    }
}
