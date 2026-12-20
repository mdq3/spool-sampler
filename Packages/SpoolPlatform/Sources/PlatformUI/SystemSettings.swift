import Foundation
#if os(iOS)
import UIKit
#endif

/// Links into the system's settings.
public enum SystemSettings {
    /// Where the user turns the microphone on for the app: the app's page in Settings on iOS, Privacy & Security →
    /// Microphone in System Settings on macOS.
    @MainActor
    public static var microphoneAccess: URL? {
        #if os(iOS)
        URL(string: UIApplication.openSettingsURLString)
        #elseif os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        #endif
    }
}
