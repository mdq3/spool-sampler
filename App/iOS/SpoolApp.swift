import SwiftUI

@main
struct SpoolApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        SpoolWindow(model: model, opensHandedFiles: true)
            .commands { ProjectCommands(model: model) }
    }
}
