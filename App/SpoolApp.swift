import PlatformUI
import SwiftUI

@main
struct SpoolApp: App {
    @State private var model = AppModel()

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                // A Mac window no smaller than the smallest phone the layout is checked on (docs/LAYOUT_TESTING.md).
                .desktopWindowMinSize(width: 375, height: 667)
                .task {
                    // Unit tests run inside the app: leave the audio (and its mic prompt) off.
                    guard !Self.isRunningTests else { return }
                    #if DEBUG
                    if let screen = AppModel.layoutScreen { model.showLayoutScreen(screen) }
                    #endif
                    await model.start()
                }
        }
        // On the Mac: a window the shape of a large phone to start with, and only the one (one engine, one window).
        .defaultSize(width: 440, height: 920)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
