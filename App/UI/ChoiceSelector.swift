import SamplerCore
import SwiftUI

/// Selector for enumerated (`SC_UNIT_CHOICE`) params, shown in the knob grid in place of a knob.
/// A few options are laid out as a radio list so they're all visible at once; longer lists
/// (LFO shape, mod destination), and params listed in `dropdownParams`, use a dropdown menu.
/// LFO shapes also show a small waveform icon (`LFOShapeIcon`).
/// Same footprint as a `Knob`.
struct ChoiceSelector: View {
    let spec: ParamSpec
    let value: Float
    let accent: Color
    let label: String
    let optionLabel: (Int) -> String
    /// Dropdown sections (e.g. LFO destinations by device). The closed menu still shows
    /// `optionLabel`, so the selection keeps its full name.
    var groups: [ChoiceGroup]? = nil
    let onChange: (Float) -> Void

    private static let radioLimit = 4
    /// Short lists that still read better as a dropdown.
    private static let dropdownParams: Set<UInt32> = [
        SC_P_ORDER.rawValue,
        SC_P_MOD1_SYNC.rawValue, SC_P_MOD2_SYNC.rawValue, SC_P_MOD3_SYNC.rawValue, SC_P_MOD4_SYNC.rawValue,
    ]
    private static let height: CGFloat = 62

    private var options: [Int] { Array(Int(spec.minValue.rounded())...Int(spec.maxValue.rounded())) }
    private var selected: Int { Int(value.rounded()) }
    private var isLFOShape: Bool { LFOShapeIcon.isShapeParam(spec.id) }

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if options.count <= Self.radioLimit && !Self.dropdownParams.contains(spec.id.rawValue) {
                    radioList
                } else {
                    dropdown
                }
            }
            .frame(height: Self.height)

            Text(label)
                .font(Theme.mono(9, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spec.name)
    }

    private var radioList: some View {
        VStack(spacing: 2) {
            ForEach(options, id: \.self) { i in
                let isOn = i == selected
                Button {
                    onChange(Float(i))
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .strokeBorder(isOn ? accent : Theme.line, lineWidth: 1.5)
                            .background(Circle().fill(isOn ? accent : .clear).padding(3))
                            .frame(width: 9, height: 9)
                        Text(optionLabel(i))
                            .font(Theme.mono(10, weight: isOn ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(isOn ? accent : Theme.dim)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isOn ? Theme.panelHi : Theme.panel, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private var dropdown: some View {
        Menu {
            if let groups {
                // A Picker inside a Menu flattens its sections, so grouped lists are built from
                // menu sections of toggles (which still show the checkmark).
                ForEach(groups) { group in
                    Section(group.title ?? "") {
                        ForEach(group.options, id: \.value) { option in
                            Toggle(option.label, isOn: Binding(
                                get: { selected == option.value },
                                set: { _ in onChange(Float(option.value)) }
                            ))
                        }
                    }
                }
            } else {
                Picker(spec.name, selection: Binding(
                    get: { selected },
                    set: { onChange(Float($0)) }
                )) {
                    ForEach(options, id: \.self) { i in
                        if isLFOShape {
                            Label { Text(optionLabel(i)) } icon: { LFOShapeIcon.image(i) }.tag(i)
                        } else {
                            Text(optionLabel(i)).tag(i)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isLFOShape {
                    LFOShapeView(shape: selected)
                        .frame(width: 18, height: 11)
                }
                Text(optionLabel(selected))
                    .font(Theme.mono(10, weight: .semibold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1)) // inset, so the Menu's clipping doesn't cut it
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed) // keep option order when the menu opens upward
        .accessibilityValue(optionLabel(selected))
    }
}
