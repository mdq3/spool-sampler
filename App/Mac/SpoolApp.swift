import SwiftUI

@main
struct SpoolApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        SpoolWindow(model: model)
            // As wide as the layout stretches, to start with, and only the one window (one engine, one window).
            .defaultSize(width: ContentView.maxWidth, height: 920)
            .windowResizability(.contentMinSize)
            .commands { AboutCommands() }
        Window("About Spool", id: AboutView.windowID) {
            AboutView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .defaultPosition(.center)
        Window("Acknowledgements", id: AcknowledgementsView.windowID) {
            AcknowledgementsView()
        }
        .defaultSize(width: 300, height: 480)
        .restorationBehavior(.disabled)
        .defaultPosition(.center)
        Settings {
            AudioSettingsView(devices: model.audio.devices)
        }
    }
}
