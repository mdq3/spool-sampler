import SwiftUI

extension Image {
    /// A template image (tinted like text, by the foreground style) of `size` points, drawn by `draw` into a context
    /// whose origin is the top left, y down (on macOS again at each scale it is shown at). For places that only take
    /// an `Image`, such as menu items.
    @MainActor
    public static func template(size: CGSize, draw: @escaping @Sendable (CGContext) -> Void) -> Image {
        #if os(iOS)
        let image = UIGraphicsImageRenderer(size: size).image { draw($0.cgContext) }
            .withRenderingMode(.alwaysTemplate)
        return Image(uiImage: image)
        #elseif os(macOS)
        let image = NSImage(size: size, flipped: true) { _ in
            if let cg = NSGraphicsContext.current?.cgContext { draw(cg) }
            return true
        }
        image.isTemplate = true
        return Image(nsImage: image)
        #endif
    }
}
