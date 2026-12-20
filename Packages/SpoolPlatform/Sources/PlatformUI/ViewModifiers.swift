import SwiftUI

extension View {
    /// The shape the context menu's preview lifts (iOS); macOS shows a plain menu at the pointer.
    public func contextMenuPreviewShape(_ shape: some Shape) -> some View {
        #if os(iOS)
        contentShape(.contextMenuPreview, shape)
        #else
        self
        #endif
    }

    /// A small title in the navigation bar (iOS); macOS has no navigation bar title modes.
    public func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

extension View {
    /// The smallest a desktop window showing this view may be made (macOS); on iOS the screen or the system decides.
    public func desktopWindowMinSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }
}
