import SwiftUI

#if os(iOS)
import UIKit

/// Hold a moment, then drag. A UIKit long press rather than SwiftUI's LongPressGesture + DragGesture,
/// which would stop the rail's scroll view from scrolling when a swipe starts on a block: this one
/// lets a quick swipe go to the scroll view and only takes the touch once the hold is recognised.
public struct HoldDrag: UIGestureRecognizerRepresentable {
    public enum Phase {
        case lifted
        case moved(CGFloat) // vertical distance from where the hold began, in points
        case dropped        // released, or the system took the touch
    }

    let onPhase: (Phase) -> Void

    public init(onPhase: @escaping (Phase) -> Void) {
        self.onPhase = onPhase
    }

    public func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    public func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.25
        return g
    }

    public func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let y = context.converter.location(in: .global).y
        switch recognizer.state {
        case .began:
            context.coordinator.startY = y
            onPhase(.lifted)
        case .changed:
            onPhase(.moved(y - context.coordinator.startY))
        case .ended, .cancelled, .failed:
            onPhase(.dropped)
        default:
            break
        }
    }

    public final class Coordinator {
        var startY: CGFloat = 0
    }
}

#elseif os(macOS)
import AppKit

/// Hold a moment, then drag (see the iOS version): a press recognizer, so a plain click still goes to the block.
public struct HoldDrag: NSGestureRecognizerRepresentable {
    public enum Phase {
        case lifted
        case moved(CGFloat) // vertical distance from where the hold began, in points
        case dropped        // released, or the system took the press
    }

    let onPhase: (Phase) -> Void

    public init(onPhase: @escaping (Phase) -> Void) {
        self.onPhase = onPhase
    }

    public func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    public func makeNSGestureRecognizer(context: Context) -> NSPressGestureRecognizer {
        let g = NSPressGestureRecognizer()
        g.minimumPressDuration = 0.25
        return g
    }

    public func handleNSGestureRecognizerAction(_ recognizer: NSPressGestureRecognizer, context: Context) {
        let y = context.converter.location(in: .global).y
        switch recognizer.state {
        case .began:
            context.coordinator.startY = y
            onPhase(.lifted)
        case .changed:
            onPhase(.moved(y - context.coordinator.startY))
        case .ended, .cancelled, .failed:
            onPhase(.dropped)
        default:
            break
        }
    }

    public final class Coordinator {
        var startY: CGFloat = 0
    }
}
#endif
