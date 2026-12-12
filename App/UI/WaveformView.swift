import SamplerCore
import SwiftUI

/// Loop overview for the selected track: peaks, loop window (may wrap), playhead,
/// chop slices and live grains.
struct WaveformView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let st = model.selectedState
        let accent = Theme.tracks[model.selectedTrack]
        let peaks = model.waveform
        let grains = model.grains

        Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(Theme.panel))

            guard !st.isEmpty else {
                ctx.draw(Text("EMPTY · press REC").font(Theme.mono(11)).foregroundStyle(Theme.dim),
                         at: CGPoint(x: w / 2, y: h / 2))
                return
            }

            let recording = st.status == SC_TRACK_RECORDING
            let windows = recording ? [] : loopSegments(start: st.loopStart, length: st.loopLength)
            for seg in windows {
                let rect = CGRect(x: CGFloat(seg.lowerBound) * w, y: 0,
                                  width: CGFloat(seg.upperBound - seg.lowerBound) * w, height: h)
                ctx.fill(Path(rect), with: .color(accent.opacity(0.12)))
            }

            // Peaks
            if !peaks.isEmpty {
                let binW = w / CGFloat(peaks.count)
                for (i, p) in peaks.enumerated() {
                    let x = CGFloat(i) * binW
                    let norm = (Float(i) + 0.5) / Float(peaks.count)
                    let inside = recording || windows.contains { $0.contains(norm) }
                    let ph = max(1, CGFloat(min(1, sqrt(p))) * (h * 0.42))
                    let rect = CGRect(x: x, y: h / 2 - ph, width: max(1, binW - 0.5), height: ph * 2)
                    ctx.fill(Path(rect), with: .color(recording ? Theme.record.opacity(0.8) : (inside ? accent : Theme.dim.opacity(0.4))))
                }
            }

            // Chop slices
            if st.mode == SC_MODE_CHOP && !recording {
                let n = max(1, Int(st.numSlices))
                for k in 0..<n {
                    let x = fract(st.loopStart + st.loopLength * Float(k) / Float(n))
                    var p = Path()
                    p.move(to: CGPoint(x: CGFloat(x) * w, y: 0))
                    p.addLine(to: CGPoint(x: CGFloat(x) * w, y: h))
                    let active = k == Int(st.currentSlice)
                    ctx.stroke(p, with: .color(active ? .white : Theme.line), lineWidth: active ? 2 : 1)
                }
            }

            // Grains
            for (i, g) in grains.enumerated() {
                let y = h * (0.2 + 0.6 * CGFloat((i * 37) % 17) / 16)
                let r: CGFloat = 3
                ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(g) * w - r, y: y - r, width: 2 * r, height: 2 * r)),
                         with: .color(.white.opacity(0.85)))
            }

            // Playhead (not meaningful while recording)
            if !recording {
                var p = Path()
                let x = CGFloat(st.playhead) * w
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h))
                ctx.stroke(p, with: .color(.white), lineWidth: 1.5)
            }

            let label = recording ? String(format: "● REC %.1fs", st.lengthSeconds)
                                  : String(format: "%.2fs · %@", st.lengthSeconds, st.statusLabel)
            ctx.draw(Text(label).font(Theme.mono(10)).foregroundStyle(recording ? Theme.record : Theme.dim),
                     at: CGPoint(x: 10, y: 12), anchor: .leading)
        }
        .overlay(alignment: .topTrailing) {
            if model.isFrozen {
                Text("FREEZE")
                    .font(Theme.mono(9, weight: .bold))
                    .foregroundStyle(Theme.freeze)
                    .padding(8)
            }
        }
    }

    private func fract(_ x: Float) -> Float { x - x.rounded(.down) }

    /// The loop window in 0..1, split in two if it wraps past the end.
    private func loopSegments(start: Float, length: Float) -> [ClosedRange<Float>] {
        let end = start + length
        if end <= 1.0001 { return [start...min(1, end)] }
        return [start...1, 0...(end - 1)]
    }
}
