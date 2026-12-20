import AppKit
import SwiftUI

/// The Mac's File menu, the usual items in the usual places (`ProjectFiles` does them): New, Open…, Open Recent,
/// Close, Save, Save As…. Close (⌘W) closes the window in front: on Spool's window that quits, asking to save first
/// (`AppDelegate`); on Settings or About it closes just that one.
struct FileCommands: Commands {
    let files: ProjectFiles

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New") { files.run { await $0.newProject() } }
                .keyboardShortcut("n")
            Button("Open…") { files.run { await $0.open() } }
                .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(files.recent, id: \.self) { url in
                    Button(ProjectStore.name(of: url)) { files.run { await $0.open(url) } }
                }
                Divider()
                Button("Clear Menu") { files.clearRecent() }
                    .disabled(files.recent.isEmpty)
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
            Button("Save") { files.run { await $0.save() } }
                .keyboardShortcut("s")
            Button("Save As…") { files.run { await $0.saveAs() } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        CommandGroup(after: .saveItem) {
            Divider()
            // The project as saved, as one .spoolz (mail, messages, AirDrop…); a project not yet saved has none.
            if let project = files.currentProject {
                ShareLink("Share…", item: SharedProject(url: project), preview: SharedProject.preview(ProjectStore.name(of: project)))
            } else {
                Button("Share…") {}.disabled(true)
            }
        }
    }
}
