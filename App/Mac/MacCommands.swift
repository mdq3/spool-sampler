import AppKit
import SwiftUI

/// The Mac's own menu items, on top of the shared ones (`SpoolCommands`): About opens the About window, and File >
/// Close ⌘W (gone with the Save items `SpoolCommands` replaces) closes the window in front. On Spool's window that
/// quits, asking to save first (`AppDelegate`); on Settings or About it closes just that one.
struct MacCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Spool") { openWindow(id: AboutView.windowID) }
        }
        CommandGroup(before: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
        }
    }
}
