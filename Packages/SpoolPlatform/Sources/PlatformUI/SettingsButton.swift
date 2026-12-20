import SwiftUI

/// A button that opens the app's Settings window (macOS: `SettingsLink`, the same as Spool > Settings… or ⌘,). iOS has
/// no Settings window of the app's own: nothing is shown there.
public struct SettingsButton<Label: View>: View {
    private let label: Label

    public init(@ViewBuilder label: () -> Label) {
        self.label = label()
    }

    public var body: some View {
        #if os(macOS)
        SettingsLink { label }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
        #else
        EmptyView()
        #endif
    }
}
