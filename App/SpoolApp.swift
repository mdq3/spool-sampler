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
                .task {
                    // Unit tests run inside the app: leave the audio (and its mic prompt) off.
                    guard !Self.isRunningTests else { return }
                    await model.start()
                }
        }
    }
}
