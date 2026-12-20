#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Whether anyone can see the app now, for work that only matters on screen.
public enum AppActivity {
    /// iOS: the app is in the background. macOS: the app is hidden, or none of its windows is visible (minimised,
    /// covered, on another Space).
    @MainActor
    public static var isInBackground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #elseif os(macOS)
        NSApplication.shared.isHidden
            || !NSApplication.shared.windows.contains { $0.occlusionState.contains(.visible) }
        #endif
    }
}
