import SwiftUI

@main
struct SpoolApp: App {
    @State private var model: AppModel = {
        let model = AppModel()
        model.movesLocalProjectsToICloud = true // the phone's projects are the ones iCloud starts with
        return model
    }()

    var body: some Scene {
        SpoolWindow(model: model, opensHandedFiles: true)
            .commands { ProjectCommands(model: model) }
    }
}
