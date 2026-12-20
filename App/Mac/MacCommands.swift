import AppKit
import PlatformUI
import SwiftUI

/// The Mac's own menu items, on top of the shared ones (`SpoolCommands`) and File's (`FileCommands`): About opens the
/// About window. Also hands the app delegate a way to put up Spool's window (`openWindow` is SwiftUI's, reached only
/// from a scene or its commands): needed when the app is started by opening a file, when SwiftUI doesn't put it up.
struct MacCommands: Commands {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = delegate.openMainWindow = { [openWindow] in openWindow(id: MainWindow.id) }
        CommandGroup(replacing: .appInfo) {
            Button("About Spool") { openWindow(id: AboutView.windowID) }
        }
    }
}
