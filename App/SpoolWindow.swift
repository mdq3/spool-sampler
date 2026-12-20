import PlatformUI
import SwiftUI

/// The app's one window, the same on every platform. Each platform's `@main` (App/iOS, App/Mac) builds on it.
struct SpoolWindow: Scene {
    let model: AppModel

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                // A Mac window no smaller than the smallest phone the layout is checked on (docs/LAYOUT_TESTING.md).
                .desktopWindowMinSize(width: 375, height: 667)
                .onPlainKey { model.handleKey($0) }
                .closingQuitsApp() // Mac: one window, so closing it quits (asking to save first)
                .task {
                    // Unit tests run inside the app: leave the audio (and its mic prompt) off.
                    guard !Self.isRunningTests else { return }
                    #if DEBUG
                    if let screen = AppModel.layoutScreen { model.showLayoutScreen(screen) }
                    #endif
                    await model.start()
                }
        }
        .commands { SpoolCommands(model: model) }
    }
}
