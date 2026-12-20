import PlatformUI
import SwiftUI

/// The app's one window, the same on every platform. Each platform's `@main` (App/iOS, App/Mac) builds on it.
struct SpoolWindow: Scene {
    let model: AppModel
    /// The Mac's Open dialog for the header's project button (nil: the projects sheet).
    var openProjectFile: (@MainActor () -> Void)? = nil
    /// Whether a `.spool` handed to the app arrives here (iOS: Files, AirDrop); the Mac's come through its app delegate.
    var opensHandedFiles = false

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some Scene {
        MainScene("Spool") {
            ContentView()
                .environment(model)
                .environment(\.openProjectFile, openProjectFile)
                // Mac: the title bar names the project, with its file (and the dot while it has unsaved changes).
                .windowDocument(title: model.displayName, file: model.currentProject?.id,
                                edited: model.isEdited)
                // A Mac window no smaller than the smallest phone the layout is checked on (docs/LAYOUT_TESTING.md).
                .desktopWindowMinSize(width: 375, height: 667)
                .modifier(HandedFiles(model: opensHandedFiles ? model : nil))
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

/// Opens a `.spool` handed to the app (`AppModel.openHandedFile`); nothing without a model.
private struct HandedFiles: ViewModifier {
    let model: AppModel?

    func body(content: Content) -> some View {
        if let model {
            content.onOpenURL { url in
                let kinds = [ProjectStore.fileExtension, ProjectStore.archiveExtension]
                guard url.isFileURL, kinds.contains(url.pathExtension) else { return }
                Task { await model.openHandedFile(url) }
            }
        } else {
            content
        }
    }
}
