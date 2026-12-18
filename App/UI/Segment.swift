import SwiftUI

/// One option in a row of options (mode, tab, band, mute / solo…): a block filled while selected, dim on the panel
/// colour otherwise.
struct SegmentLook: ViewModifier {
    let selected: Bool
    /// The block's colour while selected, and its text's.
    var fill: Color = Theme.selectedControl
    var onFill: Color = Theme.text
    /// The block's colour while not selected (clear: drawn on the row's own background).
    var idle: Color = Theme.panel
    var cornerRadius: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .foregroundStyle(selected ? onFill : Theme.dim)
            .background(selected ? fill : idle, in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(Rectangle())
    }
}

extension View {
    /// Draws the view as one option of a row (see `SegmentLook`).
    func segment(selected: Bool, fill: Color = Theme.selectedControl, onFill: Color = Theme.text,
                 idle: Color = Theme.panel, cornerRadius: CGFloat = 6) -> some View {
        modifier(SegmentLook(selected: selected, fill: fill, onFill: onFill, idle: idle, cornerRadius: cornerRadius))
    }
}

/// A button drawn as one option of a row (`SegmentLook`), filling the frame it is given: set its height (and width,
/// for a narrow one) from outside. Marked selected for VoiceOver.
struct SegmentButton<Label: View>: View {
    let selected: Bool
    var fill: Color = Theme.selectedControl
    var onFill: Color = Theme.text
    var idle: Color = Theme.panel
    var cornerRadius: CGFloat = 6
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .segment(selected: selected, fill: fill, onFill: onFill, idle: idle, cornerRadius: cornerRadius)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
