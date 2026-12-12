import SamplerCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            HeaderBar()
            TrackPads()
            WaveformView()
                .frame(height: 140)
            TransportBar()
            PageTabs()
            if model.page == .mod { ModSlotBar() }
            KnobGrid()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Text("SPOOL")
                .font(Theme.mono(18, weight: .bold))
                .tracking(4)
            Text(statusText)
                .font(Theme.mono(10))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
            Spacer()
            LevelMeter(level: model.masterPeak, color: Theme.global)
                .frame(width: 70, height: 6)
        }
    }

    private var statusText: String {
        switch model.audioStatus {
        case .idle: "starting audio…"
        case .running(let input): input ? "\(Int(model.core.sampleRate / 1000))k · mic on" : "\(Int(model.core.sampleRate / 1000))k · no mic"
        case .failed(let msg): "audio error: \(msg)"
        }
    }
}

struct LevelMeter: View {
    let level: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule()
                    .fill(level > 0.95 ? Theme.record : color)
                    .frame(width: geo.size.width * CGFloat(min(1, sqrt(max(0, level)))))
            }
        }
    }
}

struct PageTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Page.allCases) { page in
                let selected = model.page == page
                Button {
                    model.page = page
                } label: {
                    Text(page.rawValue)
                        .font(Theme.mono(11, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .foregroundStyle(selected ? Color.black : Theme.dim)
                        .background(selected ? accent(page) : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func accent(_ page: Page) -> Color {
        page == .fx ? Theme.global : Theme.tracks[model.selectedTrack]
    }
}

struct KnobGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let params = model.page.params(modSlot: model.modSlot)
        let accent = model.page == .fx ? Theme.global : Theme.tracks[model.selectedTrack]
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 14) {
            ForEach(params, id: \.rawValue) { p in
                let spec = model.spec(p)
                let value = model.value(p)
                let eff = spec.isModulatable ? model.effectiveValue(p) : nil
                Knob(
                    spec: spec,
                    value: value,
                    effective: eff,
                    accent: accent,
                    label: spec.shortName,
                    valueText: model.display(p, value)
                ) { model.set(p, $0) }
            }
        }
        .padding(.top, 4)
    }
}

struct ModSlotBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let accent = Theme.tracks[model.selectedTrack]
        let st = model.selectedState
        HStack(spacing: 6) {
            ForEach(0..<Int(SC_NUM_MODS), id: \.self) { slot in
                let selected = model.modSlot == slot
                let value = modValue(st, slot)
                Button {
                    model.modSlot = slot
                } label: {
                    VStack(spacing: 4) {
                        Text("LFO \(slot + 1)")
                            .font(Theme.mono(10, weight: .semibold))
                        BipolarBar(value: value, color: accent)
                            .frame(height: 4)
                        Text(model.modDestName(slot: slot))
                            .font(Theme.mono(8))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity)
                    .background(selected ? Theme.panelHi : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? accent : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func modValue(_ st: SCTrackState, _ slot: Int) -> Float {
        withUnsafeBytes(of: st.modValues) { $0.bindMemory(to: Float.self)[slot] }
    }
}

struct BipolarBar: View {
    let value: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let half = w / 2
            let x = CGFloat(max(-1, min(1, value))) * half
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Rectangle()
                    .fill(color)
                    .frame(width: abs(x), height: geo.size.height)
                    .offset(x: x >= 0 ? half : half + x)
            }
        }
    }
}
