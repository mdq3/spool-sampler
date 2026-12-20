import AppKit
import PlatformUI

/// The Mac app's delegate: it owns the model, so the quit can ask about unsaved work. Closing the window quits
/// (`closingQuitsApp`), and so do ⌘Q and logging out; each comes through `applicationShouldTerminate`, which asks to
/// save first when something would be lost (`AppModel.unsavedWork`):
/// - changes to the open project: Save (over it), Don't Save, Cancel;
/// - a project never saved: the same, with a name for it in the sheet (Save saves it as a new project).
/// A save that fails says why and doesn't quit.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let work = model.unsavedWork else { return .terminateNow }
        ask(about: work)
        return .terminateLater
    }

    private func ask(about work: UnsavedWork) {
        let alert = NSAlert()
        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        switch work {
        case .changes(let name):
            alert.messageText = "Do you want to save the changes to “\(name)”?"
            alert.informativeText = "Your changes will be lost if you don't save them."
        case .newProject:
            alert.messageText = "Do you want to save this project?"
            alert.informativeText = "Your work will be lost if you don't save it."
            nameField.placeholderString = "Name"
            nameField.stringValue = "Untitled"
            alert.accessoryView = nameField
        }
        alert.addButton(withTitle: "Save")
        let dontSave = alert.addButton(withTitle: "Don't Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        alert.addButton(withTitle: "Cancel") // Esc

        let answered: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            switch response {
            case .alertFirstButtonReturn:
                self?.save(work, name: nameField.stringValue)
            case .alertSecondButtonReturn:
                NSApp.reply(toApplicationShouldTerminate: true)
            default:
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        // A sheet on the main window; a window with a sheet already up (the projects sheet) gets a separate alert.
        if let window = mainWindow, window.attachedSheet == nil {
            if case .newProject = work { alert.window.initialFirstResponder = nameField }
            alert.beginSheetModal(for: window, completionHandler: answered)
        } else {
            answered(alert.runModal())
        }
    }

    private func save(_ work: UnsavedWork, name: String) {
        Task {
            do {
                switch work {
                case .changes: try await model.saveProject()
                case .newProject: try await model.saveProject(name: name, asNew: true)
                }
                NSApp.reply(toApplicationShouldTerminate: true)
            } catch {
                NSApp.reply(toApplicationShouldTerminate: false)
                let failed = NSAlert(error: error)
                failed.messageText = "The project couldn't be saved."
                failed.informativeText = error.localizedDescription
                if let window = mainWindow { failed.beginSheetModal(for: window, completionHandler: nil) } else { failed.runModal() }
            }
        }
    }

    private var mainWindow: NSWindow? { MainWindow.current.flatMap { $0.isVisible ? $0 : nil } }
}
