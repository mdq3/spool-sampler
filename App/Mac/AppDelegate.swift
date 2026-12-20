import AppKit
import PlatformUI

/// The Mac app's delegate: it owns the model and its files (`ProjectFiles`). Closing the window quits
/// (`closingQuitsApp`), and so do ⌘Q and logging out; each comes through `applicationShouldTerminate`, which asks to
/// save first when something would be lost (Save, Don't Save, Cancel; Save goes through the Save dialog for a project
/// never saved). A `.spool` opened from Finder (or dropped on the Dock icon) opens in the window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    lazy var files = ProjectFiles(model: model)
    /// Puts up Spool's window (set by `MacCommands`).
    var openMainWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.unsavedWork != nil else { return .terminateNow }
        Task { NSApp.reply(toApplicationShouldTerminate: await files.confirmUnsaved()) }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let kinds = [ProjectStore.fileExtension, ProjectStore.archiveExtension]
        guard let url = urls.first(where: { kinds.contains($0.pathExtension) }) else { return }
        model.reopensLastProject = false // opened at launch: this one, not the one open last time
        // Started by opening the file: SwiftUI leaves the window down then. Put it up (it starts the audio too).
        if MainWindow.current?.isVisible != true { openMainWindow?() }
        files.run { await $0.open(url) }
    }
}
