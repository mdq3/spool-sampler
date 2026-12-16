import SwiftUI
import UIKit

/// A tap that acts at once, plus a second action when a second tap follows quickly: the second tap of a
/// double tap runs both. Unlike SwiftUI's `onTapGesture(count: 2)` next to a single tap, the single tap
/// isn't held back while it waits to see whether a second one comes. A UIKit recognizer, so it lets a
/// swipe go to a scroll view and a hold go to a context menu or a hold-to-drag.
struct TapOrDoubleTap: UIGestureRecognizerRepresentable {
    /// How soon the second tap must follow the first.
    static let window: TimeInterval = 0.3

    /// Runs at once on every tap; what it returns, if anything, runs once the window has passed with no second tap
    /// (a single tap, told apart from the first of a double tap).
    let tap: () -> (@MainActor @Sendable () -> Void)?
    let doubleTap: () -> Void

    init(tap: @escaping () -> Void, doubleTap: @escaping () -> Void) {
        self.tap = { tap(); return nil }
        self.doubleTap = doubleTap
    }

    /// `tap` runs at once and may return a single-tap action, held back until no second tap can follow.
    init(tap: @escaping () -> (@MainActor @Sendable () -> Void)?, doubleTap: @escaping () -> Void) {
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
        let single = tap()
        c.pending?.cancel()
        c.pending = nil
        if let last = c.lastTap, now - last < Self.window {
            c.lastTap = nil // a third tap starts over
            c.haptic.impactOccurred()
            doubleTap()
        } else {
            c.lastTap = now
            if let single {
                c.pending = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Self.window))
                    guard !Task.isCancelled else { return }
                    single()
                }
            }
        }
    }

    @MainActor final class Coordinator {
        var lastTap: TimeInterval?
        var pending: Task<Void, Never>?
        let haptic = UIImpactFeedbackGenerator(style: .medium)
    }
}
