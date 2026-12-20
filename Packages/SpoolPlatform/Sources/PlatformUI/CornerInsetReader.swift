import SwiftUI

/// What a view's top-leading corner takes from it: on iPadOS 26 and later, a window's controls (the three dots at its
/// top left, shown when the window doesn't fill the screen) and the window's rounded corner.
public struct CornerInset: Equatable, Sendable {
    /// Room to leave at the leading edge, measured from the view's own edge. 0 where nothing is in the corner (iPhone, a
    /// full-screen iPad app, iPadOS before 26).
    public var leading: CGFloat = 0

    public init(leading: CGFloat = 0) {
        self.leading = leading
    }
}

#if os(iOS)
import UIKit

/// Reads `CornerInset` for the view it's the background of, and reports it whenever it changes (a window resized,
/// tiled, made full screen, rotated). UIKit has the corner-adapted safe area; SwiftUI has no counterpart, hence a
/// UIView. Put it behind the content it measures, outside any padding that depends on it, so its own frame doesn't
/// move with what it reports.
public struct CornerInsetReader: UIViewRepresentable {
    let onChange: (CornerInset) -> Void

    public init(onChange: @escaping (CornerInset) -> Void) {
        self.onChange = onChange
    }

    public func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    public func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    public final class ReaderView: UIView {
        var onChange: ((CornerInset) -> Void)?
        private var reported: CornerInset?

        override public func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override public func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        override public func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        private func report() {
            var inset = CornerInset()
            if window != nil, #available(iOS 26.0, *) {
                inset.leading = max(0, directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).leading)
            }
            guard inset != reported else { return }
            reported = inset
            // Reported after this layout pass: setting SwiftUI state in the middle of one is not allowed.
            DispatchQueue.main.async { [onChange] in onChange?(inset) }
        }
    }
}
#elseif os(macOS)
/// On macOS a window's controls sit in its title bar, outside the content: nothing in the corner, ever.
public struct CornerInsetReader: View {
    public init(onChange: @escaping (CornerInset) -> Void) {}

    public var body: some View { Color.clear }
}
#endif
