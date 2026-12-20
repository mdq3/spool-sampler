import SwiftUI

extension Color {
    /// A colour with a light and a dark value (each 0xRRGGBB) that follows the system appearance.
    public init(light: UInt32, dark: UInt32) {
        #if os(iOS)
        self.init(UIColor { $0.userInterfaceStyle == .dark ? Self.platformColor(dark) : Self.platformColor(light) })
        #elseif os(macOS)
        self.init(NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? Self.platformColor(dark) : Self.platformColor(light)
        })
        #endif
    }

    #if os(iOS)
    private static func platformColor(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    #elseif os(macOS)
    private static func platformColor(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    #endif
}
