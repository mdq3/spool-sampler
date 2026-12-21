import AppKit
import PlatformUI
import UniformTypeIdentifiers

/// The Mac's project files, done the system's way: File > New, Open… (the Open dialog), Open Recent, Save (the Save
/// dialog for a project never saved) and Save As…, a `.spool` opened from Finder, and the question before work
/// would be lost (New, Open, quitting): Save, Don't Save, Cancel. The dialogs and questions are sheets on Spool's
/// window. One project is open at a time, in the one window.
@MainActor @Observable
final class ProjectFiles {
    private let model: AppModel
    /// The recent projects (File > Open Recent), latest first.
    private(set) var recent: [URL] = []

    init(model: AppModel) {
        self.model = model
        refreshRecent()
    }

    func refreshRecent() { recent = model.projectStore.recent }

    /// The open project's file (nil until it is saved): what File > Share sends.
    var currentProject: URL? { model.currentProject?.id }

    func clearRecent() {
        model.projectStore.clearRecent()
        refreshRecent()
    }

    /// Runs a file action from a menu or button (one at a time: not while a project is read or written).
    func run(_ action: @escaping @MainActor (ProjectFiles) async -> Void) {
        guard !model.projectBusy else { return }
        Task { await action(self) }
    }

    func newProject() async {
        guard await confirmUnsaved() else { return }
        model.newProject()
    }

    func open() async {
        guard await confirmUnsaved() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.spoolProject, .spoolArchive]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if model.projectsInICloud { panel.directoryURL = model.projectStore.directory } // iCloud Drive's Spool folder
        guard await present(panel) == .OK, let url = panel.url else { return }
        await load(url)
    }

    /// Opens a `.spool` (Open Recent, Finder), asking about unsaved work first. The open project again: nothing.
    func open(_ url: URL) async {
        if let current = model.currentProject, current.id == ProjectInfo(id: url, name: "", modified: .now).id { return }
        guard await confirmUnsaved() else { return }
        await load(url)
    }

    private func load(_ url: URL) async {
        do {
            if url.pathExtension == ProjectStore.archiveExtension {
                try await model.openArchive(url) // untitled: saved where the Save dialog says
            } else {
                try await model.openProject(at: url)
            }
        } catch {
            await report(error, "The project “\(ProjectStore.name(of: url))” couldn't be opened.")
        }
        refreshRecent()
    }

    /// Saves over the open project; a project never saved goes through the Save dialog. False if not saved.
    @discardableResult
    func save() async -> Bool {
        guard model.currentProject != nil else { return await saveAs() }
        do {
            try await model.saveProject()
            return true
        } catch {
            await report(error, "The project couldn't be saved.")
            return false
        }
    }

    /// Saves to a file chosen in the Save dialog, which becomes the open project. False if not saved.
    @discardableResult
    func saveAs() async -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.spoolProject]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = model.displayName
        if let folder = model.currentProject?.id.deletingLastPathComponent() {
            panel.directoryURL = folder
        } else if model.projectsInICloud {
            panel.directoryURL = model.projectStore.directory // iCloud Drive's Spool folder
        }
        guard await present(panel) == .OK, let url = panel.url else { return false }
        do {
            try await model.saveProject(to: url)
            refreshRecent()
            return true
        } catch {
            await report(error, "The project couldn't be saved.")
            return false
        }
    }

    /// Before work would be lost: Save (the Save dialog for a project never saved), Don't Save, Cancel. True to go on.
    func confirmUnsaved() async -> Bool {
        guard model.unsavedWork != nil else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(model.displayName)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        let dontSave = alert.addButton(withTitle: "Don't Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        alert.addButton(withTitle: "Cancel") // Esc
        switch await present(alert) {
        case .alertFirstButtonReturn: return await save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    // MARK: Sheets

    /// Spool's window, to put sheets on (nil while it is hidden or already has a sheet: a separate dialog then).
    private var window: NSWindow? {
        MainWindow.current.flatMap { $0.isVisible && $0.attachedSheet == nil ? $0 : nil }
    }

    private func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window { return await panel.beginSheetModal(for: window) }
        return panel.runModal()
    }

    private func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    private func report(_ error: Error, _ message: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        _ = await present(alert)
    }
}
