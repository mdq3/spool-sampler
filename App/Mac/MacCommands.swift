import AppKit
import SwiftUI

/// The Mac's own menu items, on top of the shared ones (`SpoolCommands`) and File's (`FileCommands`): About opens the
/// About window.
struct MacCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Spool") { openWindow(id: AboutView.windowID) }
        }
    }
}
