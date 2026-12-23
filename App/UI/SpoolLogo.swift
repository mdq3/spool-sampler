import SwiftUI

/// Spool's horizontal logo (the reels and the name) for the header, in one flat colour. The artwork is a copy of
/// `logo/lockups/spool-horizontal-ink.svg` in the fold-instruments repo, with its spacing and lettering built in (the
/// letters are shapes, JetBrains Mono Bold): see `logo/guidelines` there, and copy the file again if it changes.
/// Keep at least 8 units (13.2 pt) clear on every side.
struct SpoolLogo: View {
    var color: Color = Theme.text

    /// The guidelines' unit, an eighth of the capitals' height. This is their size for the app's header, an 18 pt name:
    /// the font's em is 10.959 units.
    private static let unit: CGFloat = 18 / 10.959
    /// The artwork's size: its file has 10 to the unit.
    private static let size = CGSize(width: 67.0443 * unit, height: 9 * unit)

    var body: some View {
        Image("SpoolLogo")
            .resizable()
            .renderingMode(.template)
            .foregroundStyle(color)
            .frame(width: Self.size.width, height: Self.size.height)
            .accessibilityLabel("Spool")
    }
}

#Preview {
    SpoolLogo().padding(13.2).background(Theme.background)
}
