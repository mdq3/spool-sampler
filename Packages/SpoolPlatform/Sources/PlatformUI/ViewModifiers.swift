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

extension View {
    /// A Done button for a sheet (macOS: a sheet can't be swiped down, and Esc closes it through this button). iOS
    /// sheets are swiped down: nothing is added.
    public func sheetCloseButton() -> some View {
        #if os(macOS)
        modifier(SheetCloseButton())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct SheetCloseButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
#endif
