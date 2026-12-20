import SwiftUI

/// How soon the second tap of a double tap must follow the first.
let tapOrDoubleTapWindow: TimeInterval = 0.3

#if os(iOS)
import UIKit

/// A tap that acts at once, plus a second action when a second tap follows quickly: the second tap of a
/// double tap runs both. Unlike SwiftUI's `onTapGesture(count: 2)` next to a single tap, the single tap
/// isn't held back while it waits to see whether a second one comes. A UIKit recognizer, so it lets a
/// swipe go to a scroll view and a hold go to a context menu or a hold-to-drag.
struct TapOrDoubleTapRecognizer: UIGestureRecognizerRepresentable {
    /// How soon the second tap must follow the first.
    static let window = tapOrDoubleTapWindow

    let tap: () -> Void
    let doubleTap: () -> Void

    init(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) {
        self.tap = tap
        self.doubleTap = doubleTap
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let g = UITapGestureRecognizer()
        g.cancelsTouchesInView = false
        return g
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let c = context.coordinator
        tap()
        if let last = c.lastTap, now - last < Self.window {
            c.lastTap = nil // a third tap starts over
            c.haptic.impactOccurred()
            doubleTap()
        } else {
            c.lastTap = now
        }
    }

    @MainActor final class Coordinator {
        var lastTap: TimeInterval?
        let haptic = UIImpactFeedbackGenerator(style: .medium)
    }
}

extension View {
    /// A tap that acts at once, plus `doubleTap` when a second tap follows quickly (the second tap runs both).
    public func tapOrDoubleTap(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) -> some View {
        gesture(TapOrDoubleTapRecognizer(tap: tap, doubleTap: doubleTap))
    }
}
#elseif os(macOS)
import AppKit

extension View {
    /// A click that acts at once, plus `doubleTap` when a second click follows quickly (the second click runs both).
    public func tapOrDoubleTap(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) -> some View {
        modifier(TapOrDoubleTapModifier(tap: tap, doubleTap: doubleTap))
    }
}

/// With a mouse a click never competes with scrolling, so SwiftUI's tap does; the double is timed by hand, as on iOS,
/// so the first click isn't held back.
private struct TapOrDoubleTapModifier: ViewModifier {
    let tap: () -> Void
    let doubleTap: () -> Void
    @State private var lastTap: TimeInterval?

    func body(content: Content) -> some View {
        content.onTapGesture {
            let now = ProcessInfo.processInfo.systemUptime
            tap()
            if let last = lastTap, now - last < tapOrDoubleTapWindow {
                lastTap = nil // a third click starts over
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                doubleTap()
            } else {
                lastTap = now
            }
        }
    }
}
#endif
