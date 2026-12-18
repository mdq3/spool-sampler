import SwiftUI
import UIKit

/// What a view's top-leading corner takes from it: on iPadOS 26 and later, a window's controls (the three dots at its
/// top left, shown when the window doesn't fill the screen) and the window's rounded corner.
struct CornerInset: Equatable {
    /// Room to leave at the leading edge, measured from the view's own edge. 0 where nothing is in the corner (iPhone, a
    /// full-screen iPad app, iPadOS before 26).
    var leading: CGFloat = 0
    /// The view's width, so the caller can tell how much room is left after `leading`.
    var width: CGFloat = 0
}

/// Reads `CornerInset` for the view it's the background of, and reports it whenever it changes (a window resized,
/// tiled, made full screen, rotated). UIKit has the corner-adapted safe area; SwiftUI has no counterpart, hence a
/// UIView. Put it behind the content it measures, outside any padding that depends on it, so its own frame doesn't
/// move with what it reports.
struct CornerInsetReader: UIViewRepresentable {
    let onChange: (CornerInset) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((CornerInset) -> Void)?
        private var reported: CornerInset?

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        private func report() {
            var inset = CornerInset(width: bounds.width)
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
