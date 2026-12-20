import SwiftUI

/// The pointer's look over a control, saying what a drag or click there does (macOS). iOS shows no pointer cursor:
/// nothing changes there.
public enum PointerCursor: Equatable, Sendable {
    /// ↕: a drag up or down sets it (knobs, faders, step bars).
    case upDown
    /// ↔ with a bar: a drag moves an edge sideways (the waveform's calipers).
    case leftRight
    /// An open hand: something here can be picked up and moved.
    case grab
    /// A closed hand: being moved now.
    case grabbing
    /// A crosshair: a click puts it where the pointer is (an XY pad).
    case crosshair
}

public extension View {
    /// One cursor over the whole view; nil leaves the arrow.
    func pointerCursor(_ cursor: PointerCursor?) -> some View {
        #if os(macOS)
        pointerStyle(cursor?.style)
        #else
        self
        #endif
    }

    /// A cursor that depends on where the pointer is over the view (in the view's own coordinates), e.g. ↔ near a
    /// caliper and a hand inside the window; nil leaves the arrow. `cursor` is called again as the view updates, so it
    /// can also follow a drag in progress.
    func pointerCursor(_ cursor: @escaping (CGPoint) -> PointerCursor?) -> some View {
        #if os(macOS)
        modifier(HoverCursor(cursor: cursor))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct HoverCursor: ViewModifier {
    let cursor: (CGPoint) -> PointerCursor?
    @State private var location: CGPoint?

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): location = p
                case .ended: location = nil
                }
            }
            .pointerStyle(location.flatMap(cursor)?.style)
    }
}

extension PointerCursor {
    var style: PointerStyle {
        switch self {
        case .upDown: .frameResize(position: .top)
        case .leftRight: .columnResize
        case .grab: .grabIdle
        case .grabbing: .grabActive
        case .crosshair: .rectSelection
        }
    }
}
#endif
