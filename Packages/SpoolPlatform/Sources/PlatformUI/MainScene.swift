import SwiftUI

/// The app's one window as a scene. macOS: a single `Window` (one engine, one window: no File > New Window, and it is
/// put up even when the app is started by opening a file, which a `WindowGroup` leaves to the app). iOS: a
/// `WindowGroup`, as iOS scenes are.
public struct MainScene<Content: View>: Scene {
    private let title: String
    private let content: () -> Content

    public init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public var body: some Scene {
        #if os(macOS)
        Window(title, id: MainWindow.id, content: content)
        #else
        WindowGroup(title, content: content)
        #endif
    }
}
