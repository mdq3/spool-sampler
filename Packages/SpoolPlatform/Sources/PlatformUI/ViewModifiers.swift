import SwiftUI
#if os(macOS)
import AppKit
#endif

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
    /// A `Menu` drawn as just its label (macOS puts it in a bordered button with its own arrow otherwise); on iOS it
    /// already is.
    public func customMenuLabel() -> some View {
        #if os(macOS)
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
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

extension View {
    /// The window's title and its document (macOS: the title bar shows the name with the file's icon, which can be
    /// dragged or ⌘-clicked for its folder, and the close button's dot while `edited`). iOS: nothing (no title bar).
    public func windowDocument(title: String, file: URL?, edited: Bool) -> some View {
        #if os(macOS)
        modifier(WindowDocument(title: title, file: file, edited: edited))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct WindowDocument: ViewModifier {
    let title: String
    let file: URL?
    let edited: Bool
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        Group {
            if let file {
                content.navigationTitle(title).navigationDocument(file)
            } else {
                content.navigationTitle(title)
            }
        }
        .background(WindowReader { window = $0 })
        .onChange(of: edited, initial: true) { window?.isDocumentEdited = edited }
        .onChange(of: window) { window?.isDocumentEdited = edited }
    }
}
#endif
