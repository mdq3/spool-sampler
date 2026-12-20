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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.unsavedWork != nil else { return .terminateNow }
        Task { NSApp.reply(toApplicationShouldTerminate: await files.confirmUnsaved()) }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.pathExtension == ProjectStore.fileExtension }) else { return }
        model.reopensLastProject = false // opened at launch: this one, not the one open last time
        files.run { await $0.open(url) }
    }
}
