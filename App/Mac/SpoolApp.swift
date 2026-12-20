import SwiftUI

@main
struct SpoolApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        SpoolWindow(model: model)
            // A window the shape of a large phone to start with, and only the one (one engine, one window).
            .defaultSize(width: 440, height: 920)
            .windowResizability(.contentMinSize)
        Settings {
            AudioSettingsView(devices: model.audio.devices)
        }
    }
}
