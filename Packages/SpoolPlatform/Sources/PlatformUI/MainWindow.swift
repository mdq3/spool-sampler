import SwiftUI
#if os(macOS)
import AppKit
#endif

public extension View {
    /// Marks the view's window as the app's one main window (macOS): closing it (its close button, File > Close)
    /// quits the app instead, through the usual quit (`applicationShouldTerminate`, where unsaved work is asked
    /// about), and the other windows go with it. iOS: nothing.
    func closingQuitsApp() -> some View {
        #if os(macOS)
        modifier(MainWindowModifier())
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The window marked with `closingQuitsApp` (the app's own, not Settings or About): where the quit puts its sheets.
@MainActor public enum MainWindow {
    public internal(set) static weak var current: NSWindow?
    /// The main scene's id (`MainScene`), for `openWindow(id:)`.
    public static let id = "main"
}

private struct MainWindowModifier: ViewModifier {
    @State private var watch = Watch()

    func body(content: Content) -> some View {
        content.background(WindowReader { watch.window = $0 })
    }

    @MainActor private final class Watch {
        private let interceptor = CloseInterceptor()
        private var observer: NSObjectProtocol?

        weak var window: NSWindow? {
            didSet {
                guard window !== oldValue else { return }
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                guard let window else { return }
                MainWindow.current = window
                wrap(window)
                // SwiftUI may set its own delegate again: wrap it again whenever the window comes to the front.
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.window.map { self?.wrap($0) } }
                }
            }
        }

        private func wrap(_ window: NSWindow) {
            guard window.delegate !== interceptor else { return }
            interceptor.original = window.delegate
            window.delegate = interceptor
        }
    }
}

/// Stands in as the window's delegate: answers whether it should close (no: the app quits instead) and hands every
/// other delegate call to the delegate it replaced (SwiftUI's).
private final class CloseInterceptor: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Next turn of the run loop: not from inside the close, as the quit may put up a sheet on this window. From a
        // run-loop timer, not the main dispatch queue: the quit waits (in a run loop of its own) for the app's answer,
        // which is async work on the main queue, and that can't run while a block of the same queue waits for it.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        return false
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }
}
#endif
