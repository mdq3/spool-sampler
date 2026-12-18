import SwiftUI

/// A capsule track filled from one end by `fraction` (0…1): levels, MIX, gain reduction, CPU. Fills the frame it is
/// given; the fill is clipped to the track, so a sliver of it stays inside the track's rounded end.
struct BarMeter: View {
    let fraction: Double
    let fill: Color
    var track: Color = Theme.line
    /// Horizontal fills from the left, vertical from the bottom.
    var axis: Axis = .horizontal
    /// The fill's least length while `fraction` is above 0, so a little shows at all.
    var minFill: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let horizontal = axis == .horizontal
            let full = horizontal ? geo.size.width : geo.size.height
            let f = min(1, max(0, fraction))
            let length = f > 0 ? max(minFill, full * f) : 0
            ZStack(alignment: horizontal ? .leading : .bottom) {
                Capsule().fill(track)
                Capsule()
                    .fill(fill)
                    .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
            }
            .clipShape(Capsule())
        }
    }
}

/// An output level: on a square-root scale (quiet sounds still show), red near full scale.
struct LevelMeter: View {
    let level: Float
    let color: Color
    var track: Color = Theme.line
    var axis: Axis = .horizontal

    var body: some View {
        BarMeter(fraction: Double(sqrt(max(0, level))), fill: level > 0.95 ? Theme.record : color, track: track,
                 axis: axis)
    }
}

/// A track's output level, read here so that only the meter redraws as it moves.
struct TrackLevelMeter: View {
    let track: TrackTelemetry
    let color: Color
    var trackColor: Color = Theme.line
    var axis: Axis = .horizontal

    var body: some View {
        LevelMeter(level: track.peak, color: color, track: trackColor, axis: axis)
    }
}

/// A bipolar value (-1…1) as a bar from the centre: to the right when positive, to the left when negative.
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
