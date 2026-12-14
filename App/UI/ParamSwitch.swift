import SwiftUI

/// Toggle switch for Off/On params (`ParamSpec.isOnOff`), shown in the knob grid in place of a knob.
/// The whole cell is the tap target; the switch fills with the accent when on. Same height as a `Knob` of `height`.
struct ParamSwitch: View {
    let spec: ParamSpec
    let isOn: Bool
    let accent: Color
    let label: String
    /// Faded and ignoring taps, like a disabled `Knob`.
    var disabled = false
    /// Matches the knobs it sits beside.
    var height: CGFloat = 62
    let onChange: (Bool) -> Void

    var body: some View {
        VStack(spacing: 4) {
            Toggle(spec.name, isOn: Binding(get: { isOn }, set: { onChange($0) }))
                .toggleStyle(CellSwitchStyle(accent: accent))
                .frame(height: height)
                .opacity(disabled ? 0.35 : 1)
                .allowsHitTesting(!disabled)
                .disabled(disabled)

            Text(label)
                .font(Theme.mono(9, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

/// A bare sliding switch centred in its cell (no box, like a knob).
/// The whole cell stays the tap target.
private struct CellSwitchStyle: ToggleStyle {
    let accent: Color

    private static let trackSize = CGSize(width: 44, height: 26)

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button {
            configuration.isOn.toggle()
        } label: {
            track(on)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }

    private func track(_ on: Bool) -> some View {
        Capsule()
            .fill(on ? accent : Theme.line) // off: the knobs' unfilled-arc colour
            .frame(width: Self.trackSize.width, height: Self.trackSize.height)
            .overlay(alignment: on ? .trailing : .leading) {
                // onAccent when on: in dark mode the global accent is the thumb's own colour.
                Circle()
                    .fill(on ? Theme.onAccent : Theme.thumb)
                    .padding(3)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            }
            .animation(.snappy(duration: 0.18), value: on)
    }
}
