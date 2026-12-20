import SwiftUI

#if os(iOS)
import UIKit

/// A tap that acts at once, plus a second action when a second tap follows quickly: the second tap of a
/// double tap runs both. Unlike SwiftUI's `onTapGesture(count: 2)` next to a single tap, the single tap
/// isn't held back while it waits to see whether a second one comes. A UIKit recognizer, so it lets a
/// swipe go to a scroll view and a hold go to a context menu or a hold-to-drag.
public struct TapOrDoubleTap: UIGestureRecognizerRepresentable {
    /// How soon the second tap must follow the first.
    public static let window: TimeInterval = 0.3

    let tap: () -> Void
    let doubleTap: () -> Void

    public init(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) {
        self.tap = tap
        self.doubleTap = doubleTap
    }

    public func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    public func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let g = UITapGestureRecognizer()
        g.cancelsTouchesInView = false
        return g
    }

    public func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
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

    @MainActor public final class Coordinator {
        var lastTap: TimeInterval?
        let haptic = UIImpactFeedbackGenerator(style: .medium)
    }
}
#elseif os(macOS)
import AppKit

/// A click that acts at once, plus a second action when a second click follows quickly (see the iOS version).
public struct TapOrDoubleTap: NSGestureRecognizerRepresentable {
    /// How soon the second click must follow the first.
    public static let window: TimeInterval = 0.3

    let tap: () -> Void
    let doubleTap: () -> Void

    public init(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) {
        self.tap = tap
        self.doubleTap = doubleTap
    }

    public func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    public func makeNSGestureRecognizer(context: Context) -> NSClickGestureRecognizer {
        let g = NSClickGestureRecognizer()
        g.delaysPrimaryMouseButtonEvents = false
        return g
    }

    public func handleNSGestureRecognizerAction(_ recognizer: NSClickGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let c = context.coordinator
        tap()
        if let last = c.lastTap, now - last < Self.window {
            c.lastTap = nil // a third click starts over
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            doubleTap()
        } else {
            c.lastTap = now
        }
    }

    @MainActor public final class Coordinator {
        var lastTap: TimeInterval?
    }
}
#endif
