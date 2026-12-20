import SwiftUI
#if os(macOS)
import AppKit
#endif

/// One scroll-wheel or trackpad scroll event over a view.
public struct ScrollWheelStep: Sendable {
    /// Up (away from you, physically, whatever the scrolling direction setting) is positive. In points when
    /// `isPrecise` (a trackpad, a Magic Mouse), else in lines (a wheel's notches).
    public let deltaY: CGFloat
    public let isPrecise: Bool
    /// ⇧ or ⌥ held: the view should move in finer steps.
    public let fine: Bool
}

public extension View {
    /// Calls `action` for each scroll over this view, and keeps the scroll from also scrolling what it sits in. macOS
    /// only; elsewhere it does nothing.
    func onScrollWheel(isEnabled: Bool = true, _ action: @escaping @MainActor (ScrollWheelStep) -> Void) -> some View {
        #if os(macOS)
        modifier(ScrollWheelModifier(isEnabled: isEnabled, action: action))
        #else
        self
        #endif
    }
}

/// Modifier keys that change how a pointer gesture acts.
public enum PointerModifiers {
    /// ⇧ or ⌥ held (macOS): a drag moves a control in finer steps. Always false on iOS.
    @MainActor public static var fine: Bool {
        #if os(macOS)
        !NSEvent.modifierFlags.intersection([.shift, .option]).isEmpty
        #else
        false
        #endif
    }
}

#if os(macOS)
/// While the pointer is over the view, a local monitor takes the window's scroll events (they are delivered to the view
/// under the pointer's scroll view, not to SwiftUI views).
private struct ScrollWheelModifier: ViewModifier {
    let isEnabled: Bool
    let action: @MainActor (ScrollWheelStep) -> Void
    @State private var box = Box()

    func body(content: Content) -> some View {
        box.action = isEnabled ? action : nil
        return content
            .onHover { inside in
                if inside { box.install() } else { box.remove() }
            }
            .onDisappear { box.remove() }
    }

    /// Holds the monitor and the latest action (the view's closure changes with each update).
    @MainActor private final class Box {
        var action: (@MainActor (ScrollWheelStep) -> Void)?
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // Only the vertical part: a mostly sideways swipe still scrolls what's around.
                guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return event }
                let dy = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
                let step = ScrollWheelStep(deltaY: dy, isPrecise: event.hasPreciseScrollingDeltas,
                                           fine: !event.modifierFlags.intersection([.shift, .option]).isEmpty)
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let action = self?.action else { return false }
                    if step.deltaY != 0 { action(step) }
                    return true
                }
                return taken ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
#endif
