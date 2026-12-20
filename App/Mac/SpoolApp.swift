import SwiftUI

@main
struct SpoolApp: App {
    /// Owns the model (`AppDelegate.model`), so quitting can ask to save it first.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        SpoolWindow(model: model, openProjectFile: { delegate.files.run { await $0.open() } })
            // As wide as the layout stretches, to start with, and only the one window (one engine, one window).
            .defaultSize(width: ContentView.maxWidth, height: 920)
            .windowResizability(.contentMinSize)
            .commands {
                MacCommands(delegate: delegate)
                FileCommands(files: delegate.files)
            }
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
