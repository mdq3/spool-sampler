import SamplerCore
import SwiftUI

/// Selector for enumerated (`SC_UNIT_CHOICE`) params, shown in the knob grid in place of a knob.
/// A dropdown menu, so the whole control is one finger-sized tap target, or (`.split`) a row of
/// full-height buttons, one per option, for short lists given a wider cell (`Page.columnSpan`).
/// LFO shapes also show a small waveform icon (`LFOShapeIcon`). Same height as a `Knob`.
struct ChoiceSelector: View {
    let spec: ParamSpec
    let value: Float
    let accent: Color
    let label: String
    let optionLabel: (Int) -> String
    /// Dropdown sections (e.g. LFO destinations by device). The closed menu still shows
    /// `optionLabel`, so the selection keeps its full name.
    var groups: [ChoiceGroup]? = nil
    /// The options offered, if not all of the param's range (the selected one is always listed).
    var offered: [Int]? = nil
    var style: Style = .dropdown
    /// Faded and ignoring taps, like a disabled `Knob`.
    var disabled = false
    let onChange: (Float) -> Void

    enum Style { case dropdown, split }

    private static let height: CGFloat = 62

    private var options: [Int] {
        let all = Array(Int(spec.minValue.rounded())...Int(spec.maxValue.rounded()))
        guard let offered else { return all }
        return all.filter { offered.contains($0) || $0 == selected }
    }
    private var selected: Int { Int(value.rounded()) }
    private var isLFOShape: Bool { LFOShapeIcon.isShapeParam(spec.id) }

    var body: some View {
        VStack(spacing: 4) {
            Group {
                switch style {
                case .dropdown: dropdown
                case .split: split
                }
            }
            .frame(height: Self.height)
            .opacity(disabled ? 0.35 : 1)
            .allowsHitTesting(!disabled)
            .disabled(disabled)

            Text(label)
                .font(Theme.mono(9, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spec.name)
    }

    private var split: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { i in
                let isOn = i == selected
                Button {
                    onChange(Float(i))
                } label: {
                    Text(optionLabel(i).uppercased())
                        .font(Theme.mono(10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .foregroundStyle(isOn ? Theme.onAccent : Theme.dim)
                        .background(isOn ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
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
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed) // keep option order when the menu opens upward
        .accessibilityValue(optionLabel(selected))
    }
}

/// The comb filter's KEY (`SC_P_FILTER_KEY`) and its ROOT (`SC_P_FILTER_ROOT`) as one dropdown, read as a key:
/// "A Minor Pent". The menu lists the scales, with the root notes in a submenu (once a scale is picked).
/// Looks like a `ChoiceSelector` dropdown; the cell is `height` tall, to line up with the knob beside it.
struct KeySelector: View {
    @Environment(AppModel.self) private var model
    let accent: Color
    var height: CGFloat = 62

    private static let boxHeight: CGFloat = 62
    private var scale: Int { Int(model.value(SC_P_FILTER_KEY).rounded()) }
    private var root: Int { Int(model.value(SC_P_FILTER_ROOT).rounded()) }
    private var hasRoot: Bool { scale > Int(SC_SCALE_CHROMATIC.rawValue) }

    private func label(_ p: SCParamID, _ i: Int) -> String { model.display(p, Float(i)) }

    /// "Off", "Chromatic", or the root and scale: "A Minor Pent".
    private var summary: String {
        hasRoot ? "\(label(SC_P_FILTER_ROOT, root)) \(label(SC_P_FILTER_KEY, scale))" : label(SC_P_FILTER_KEY, scale)
    }

    var body: some View {
        let disabled = model.isDisabled(SC_P_FILTER_KEY)
        VStack(spacing: 4) {
            Menu {
                Section("Scale") {
                    ForEach(0..<Int(SC_SCALE_COUNT.rawValue), id: \.self) { i in
                        Toggle(label(SC_P_FILTER_KEY, i), isOn: Binding(
                            get: { scale == i },
                            set: { _ in model.set(SC_P_FILTER_KEY, Float(i)) }
                        ))
                    }
                }
                if hasRoot {
                    Menu("Root: \(label(SC_P_FILTER_ROOT, root))") {
                        ForEach(0..<12, id: \.self) { i in
                            Toggle(label(SC_P_FILTER_ROOT, i), isOn: Binding(
                                get: { root == i },
                                set: { _ in model.set(SC_P_FILTER_ROOT, Float(i)) }
                            ))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(summary)
                        .font(Theme.mono(10, weight: .semibold))
                        .lineLimit(2)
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
                .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .accessibilityLabel(model.spec(SC_P_FILTER_KEY).name)
            .accessibilityValue(summary)
            .frame(height: Self.boxHeight)
            .frame(height: height)
            .opacity(disabled ? 0.35 : 1)
            .allowsHitTesting(!disabled)
            .disabled(disabled)

            Text(model.spec(SC_P_FILTER_KEY).shortName)
                .font(Theme.mono(9, weight: .semibold))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
        }
    }
}
