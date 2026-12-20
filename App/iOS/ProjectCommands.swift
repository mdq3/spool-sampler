import SwiftUI

/// File's project items on an iPad's keyboard shortcuts list: they open the projects sheet, where projects are named,
/// saved and opened (the Mac has the system's file dialogs instead, App/Mac/FileCommands).
struct ProjectCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project") {
                if model.hasUnsavedChanges { model.nav.projects = .newProject } else { model.newProject() }
            }
            .keyboardShortcut("n")
            Button("Projects…") { openProjects(.browse) }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { save() }
                .keyboardShortcut("s")
            Button("Save As New…") { openProjects(.saveAsNew) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
    }

    private func openProjects(_ request: ProjectsRequest) {
        model.refreshProjects()
        model.nav.projects = request
    }

    /// Over the open project; an untitled one is named first (Save As New…).
    private func save() {
        guard model.currentProject != nil else { return openProjects(.saveAsNew) }
        guard !model.projectBusy else { return }
        Task {
            do { try await model.saveProject() } catch { openProjects(.failed(error.localizedDescription)) }
        }
    }
}
