import SwiftUI

/// What a hold-and-drag reports (`holdDrag(onPhase:)`).
public enum HoldDragPhase {
    case lifted
    case moved(CGFloat) // vertical distance from where the hold began, in points
    case dropped        // released, or the system took the touch
}

#if os(iOS)
import UIKit

/// Hold a moment, then drag. A UIKit long press rather than SwiftUI's LongPressGesture + DragGesture,
/// which would stop the rail's scroll view from scrolling when a swipe starts on a block: this one
/// lets a quick swipe go to the scroll view and only takes the touch once the hold is recognised.
struct HoldDragRecognizer: UIGestureRecognizerRepresentable {
    let onPhase: (HoldDragPhase) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.25
        return g
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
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

    final class Coordinator {
        var startY: CGFloat = 0
    }
}

extension View {
    /// Hold a moment, then drag: reports the hold, the drag's vertical distance and the drop.
    public func holdDrag(onPhase: @escaping (HoldDragPhase) -> Void) -> some View {
        gesture(HoldDragRecognizer(onPhase: onPhase))
    }
}
#elseif os(macOS)
extension View {
    /// Drag to move: reports the lift, the drag's vertical distance and the drop. With a mouse a drag never means
    /// scrolling, so no hold is needed first: the drag lifts once it has moved a few points, and a click (no movement)
    /// still goes to the view's tap. (A `LongPressGesture` here would claim the click as the mouse goes down, so a tap
    /// attached around it would never fire.)
    public func holdDrag(onPhase: @escaping (HoldDragPhase) -> Void) -> some View {
        modifier(HoldDragModifier(onPhase: onPhase))
    }
}

private struct HoldDragModifier: ViewModifier {
    let onPhase: (HoldDragPhase) -> Void
    @State private var lifted = false

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { drag in
                    if !lifted {
                        lifted = true
                        onPhase(.lifted)
                    }
                    onPhase(.moved(drag.translation.height))
                }
                .onEnded { _ in
                    lifted = false
                    onPhase(.dropped)
                }
        )
    }
}
#endif
