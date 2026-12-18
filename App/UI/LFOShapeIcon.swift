import SamplerCore
import SwiftUI
import UIKit

/// Small waveform pictures for the LFO shapes (`SCLfoShape`: Sine, Tri, Saw, Ramp, Square, Random (S&H), Glide,
/// Pulse).
enum LFOShapeIcon {
    static let count = Int(SC_SHAPE_COUNT.rawValue)

    /// True for the per-LFO SHAPE params.
    static func isShapeParam(_ id: SCParamID) -> Bool {
        let first = Int(SC_P_MOD1_SHAPE.rawValue), raw = Int(id.rawValue)
        guard raw >= first, raw < first + Int(SC_NUM_MODS) * Int(SC_MOD_FIELDS) else { return false }
        return (raw - first) % Int(SC_MOD_FIELDS) == Int(SC_MOD_SHAPE.rawValue)
    }

    /// Waveform points in a unit square (x 0…1 left→right, y 0…1 bottom→top).
    static func points(_ shape: Int) -> [CGPoint] {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func sampled(_ n: Int = 48, _ f: (CGFloat) -> CGFloat) -> [CGPoint] {
            (0...n).map { i in let x = CGFloat(i) / CGFloat(n); return p(x, f(x)) }
        }
        switch SCLfoShape(rawValue: UInt32(max(0, shape))) {
        case SC_SHAPE_SINE: // sine, one cycle
            return sampled { 0.5 + 0.5 * sin(2 * .pi * $0) }
        case SC_SHAPE_TRI: // triangle, one cycle starting low
            return [p(0, 0), p(0.5, 1), p(1, 0)]
        case SC_SHAPE_SAW: // saw (rising), two cycles
            return [p(0, 0), p(0.5, 1), p(0.5, 0), p(1, 1), p(1, 0)]
        case SC_SHAPE_RAMP: // ramp (falling), two cycles
            return [p(0, 0), p(0, 1), p(0.5, 0), p(0.5, 1), p(1, 0)]
        case SC_SHAPE_SQUARE: // square, two cycles
            return [p(0, 0), p(0, 1), p(0.25, 1), p(0.25, 0), p(0.5, 0), p(0.5, 1),
                    p(0.75, 1), p(0.75, 0), p(1, 0)]
        case SC_SHAPE_RANDOM: // random (sample & hold): held random steps
            let levels: [CGFloat] = [0.55, 0.15, 0.9, 0.4, 0.75, 0.05]
            var pts: [CGPoint] = []
            for (i, y) in levels.enumerated() {
                let x0 = CGFloat(i) / CGFloat(levels.count), x1 = CGFloat(i + 1) / CGFloat(levels.count)
                pts += [p(x0, y), p(x1, y)]
            }
            return pts
        case SC_SHAPE_GLIDE: // glide: smooth random wander
            return sampled { x in
                0.5 + 0.28 * sin(2 * .pi * (1.3 * x + 0.1)) + 0.17 * sin(2 * .pi * (3.1 * x + 0.6))
            }
        case SC_SHAPE_PULSE: // pulse: two exponential-decay spikes
            var pts: [CGPoint] = []
            for c in 0..<2 {
                let x0 = CGFloat(c) * 0.5
                pts.append(p(x0, 0))
                pts += (0...16).map { i in
                    let t = CGFloat(i) / 16
                    return p(x0 + 0.5 * t, exp(-6 * t))
                }
            }
            return pts
        default:
            return [p(0, 0.5), p(1, 0.5)]
        }
    }

    static func path(_ shape: Int, in rect: CGRect) -> Path {
        var path = Path()
        let pts = points(shape).map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.maxY - $0.y * rect.height) }
        path.addLines(pts)
        return path
    }

    /// Template image for places that only take an `Image` (menu items). Cached per shape.
    @MainActor static func image(_ shape: Int) -> Image {
        if let cached = cache[shape] { return Image(uiImage: cached) }
        let size = CGSize(width: 22, height: 14), lineWidth: CGFloat = 1.6
        let ui = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth, dy: lineWidth)
            let cg = ctx.cgContext
            cg.addPath(path(shape, in: rect).cgPath)
            cg.setLineWidth(lineWidth)
            cg.setLineJoin(.round)
            cg.setLineCap(.round)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
        cache[shape] = ui
        return Image(uiImage: ui)
    }

    @MainActor private static var cache: [Int: UIImage] = [:]
}

/// The LFO shape drawn as a stroked line, sized by its frame.
struct LFOShapeView: View {
    let shape: Int
    var lineWidth: CGFloat = 1.5

    var body: some View {
        WaveShape(shape: shape)
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .padding(lineWidth / 2)
    }

    private struct WaveShape: Shape {
        let shape: Int
        func path(in rect: CGRect) -> Path { LFOShapeIcon.path(shape, in: rect) }
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 10) {
        ForEach(0..<LFOShapeIcon.count, id: \.self) { i in
            HStack {
                LFOShapeView(shape: i).frame(width: 26, height: 14)
                LFOShapeIcon.image(i)
            }
        }
    }
    .padding()
}
