import SwiftUI

@main
struct SpoolApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        SpoolWindow(model: model)
            .commands { ProjectCommands(model: model) }
    }
}
