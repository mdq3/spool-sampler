import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A key pressed on its own (no ⌘, ⌃ or ⌥; ⇧ only as part of a character), for single-key commands.
public enum PlainKey: Equatable, Sendable {
    case character(Character)
    case space
    case escape
    case left, right, up, down
}

public extension View {
    /// Calls `handler` for each plain key pressed while this view's window is in front with nothing being typed into
    /// and no sheet over it; a key the handler takes (returns true) goes no further. Plain keys can't be menu
    /// shortcuts: those fire even while a text field is being typed in. macOS only; elsewhere it does nothing.
    func onPlainKey(_ handler: @escaping @MainActor (PlainKey) -> Bool) -> some View {
        #if os(macOS)
        modifier(PlainKeyModifier(handler: handler))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PlainKeyModifier: ViewModifier {
    let handler: @MainActor (PlainKey) -> Bool
    @State private var box = Box()

    func body(content: Content) -> some View {
        box.handler = handler
        return content
            .background(WindowReader { box.window = $0 })
            .onAppear { box.install() }
            .onDisappear { box.remove() }
    }

    @MainActor private final class Box {
        var handler: (@MainActor (PlainKey) -> Bool)?
        weak var window: NSWindow?
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                      let key = Self.key(event) else { return event }
                let windowNumber = event.windowNumber
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, window.windowNumber == windowNumber,
                          window.attachedSheet == nil, !(window.firstResponder is NSText),
                          let handler = self.handler else { return false }
                    return handler(key)
                }
                return taken ? nil : event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        nonisolated private static func key(_ event: NSEvent) -> PlainKey? {
            switch event.keyCode {
            case 49: return .space
            case 53: return .escape
            case 123: return .left
            case 124: return .right
            case 125: return .down
            case 126: return .up
            default:
                guard let c = event.charactersIgnoringModifiers?.lowercased().first, c.isLetter || c.isNumber
                else { return nil }
                return .character(c)
            }
        }
    }
}

/// Reports the window a view is in (and again if it moves to another).
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found(window)
        }
    }
}
#endif
