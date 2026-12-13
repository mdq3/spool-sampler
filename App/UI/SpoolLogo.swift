import SwiftUI

/// The app icon's two tape reels joined by the tape loop (without the lower guide roller),
/// drawn as a monochrome mark for the header. Geometry follows design/app-icon/svg/AppIcon.svg.
struct SpoolLogo: View {
    var color: Color = Theme.text

    // Icon geometry, in the SVG's units.
    private static let centers: [CGPoint] = [CGPoint(x: 295.9, y: 396.1), CGPoint(x: 728.1, y: 396.1)]
    private static let rimRadius: CGFloat = 173.9     // reel rim / tape path (stroke centre)
    private static let spokeOuter: CGFloat = 139.2
    private static let spokeInner: CGFloat = 69.6
    private static let hubRadius: CGFloat = 27.2
    private static let strokeWidth: CGFloat = 20
    /// Bounds of the drawing including the stroke.
    private static let bounds = CGRect(x: 122 - 10, y: 222.1 - 10, width: 780 + 20, height: 347.9 + 20)

    var body: some View {
        Canvas { ctx, size in
            let b = Self.bounds
            let s = min(size.width / b.width, size.height / b.height)
            ctx.translateBy(x: (size.width - b.width * s) / 2, y: (size.height - b.height * s) / 2)
            ctx.scaleBy(x: s, y: s)
            ctx.translateBy(x: -b.minX, y: -b.minY)

            // Keep the line from going hairline-thin at header size.
            let lineWidth = max(Self.strokeWidth, 1.3 / s)
            let shading = GraphicsContext.Shading.color(color)

            // Tape loop: around the outside of both reels, straight runs top and bottom.
            let (l, r, rad) = (Self.centers[0], Self.centers[1], Self.rimRadius)
            var tape = Path()
            tape.move(to: CGPoint(x: l.x, y: l.y - rad))
            tape.addLine(to: CGPoint(x: r.x, y: r.y - rad))
            tape.addArc(center: r, radius: rad, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            tape.addLine(to: CGPoint(x: l.x, y: l.y + rad))
            tape.addArc(center: l, radius: rad, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            tape.closeSubpath()
            ctx.stroke(tape, with: shading, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            for c in Self.centers {
                // Reel rim.
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)),
                           with: shading, lineWidth: lineWidth)
                // Three spoke wedges (wider at the rim than at the hub), top and lower sides.
                for k in 0..<3 {
                    let mid = -90.0 + Double(k) * 120
                    var w = Path()
                    w.addArc(center: c, radius: Self.spokeOuter,
                             startAngle: .degrees(mid - 37), endAngle: .degrees(mid + 37), clockwise: false)
                    w.addArc(center: c, radius: Self.spokeInner,
                             startAngle: .degrees(mid + 28), endAngle: .degrees(mid - 28), clockwise: true)
                    w.closeSubpath()
                    ctx.fill(w, with: shading)
                }
                // Hub.
                let h = Self.hubRadius
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - h, y: c.y - h, width: h * 2, height: h * 2)), with: shading)
            }
        }
        .aspectRatio(Self.bounds.width / Self.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

#Preview {
    SpoolLogo().frame(height: 120).padding().background(Color.black)
}
