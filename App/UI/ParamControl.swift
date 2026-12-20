import SamplerCore
import SwiftUI

/// A knob, or a selector for choice params, coloured by whom the param belongs to: the one control for a param
/// anywhere in the app.
struct ParamControl: View {
    @Environment(AppModel.self) private var model
    let param: SCParamID
    /// The track whose value it shows and sets (the selected one when nil, as on the pages); global params ignore it.
    var track: Int? = nil
    var size: CGFloat = 62
    /// The caption under it, if not the param's short name.
    var label: String? = nil

    var body: some View {
        // A switched-off effect or LFO greys its controls but leaves them adjustable.
        let off = model.isSwitchedOff(param, track: track)
        control
            .saturation(off ? 0 : 1)
            .opacity(off ? 0.4 : 1)
            .animation(.easeOut(duration: 0.15), value: off)
    }

    @ViewBuilder private var control: some View {
        let p = model.shownParam(param, track: track)
        let spec = model.spec(p)
        let value = model.value(p, track: track)
        let accent = spec.isGlobal ? Theme.global : Theme.tracks[track ?? model.selectedTrack]
        let caption = label ?? model.caption(p, track: track)
        let disabled = model.isDisabled(p, track: track)
        let set = { (v: Float) in model.set(p, v, track: track) }
        if p == SC_P_FILTER_KEY {
            KeySelector(accent: accent, height: size)
        } else if spec.isOnOff {
            ParamSwitch(spec: spec, isOn: value > 0.5, accent: accent, label: caption,
                        disabled: disabled, height: size) { set($0 ? 1 : 0) }
        } else if spec.unit == SC_UNIT_CHOICE {
            ChoiceSelector(
                spec: spec,
                value: value,
                accent: accent,
                label: caption,
                optionLabel: { model.display(p, Float($0)) },
                groups: Page.modSlot(of: p).flatMap { Page.isModDestParam(p) ? model.modDestGroups(slot: $0) : nil },
                offered: model.offeredChoices(p),
                style: Page.columnSpan(p) > 1 ? .split : .dropdown,
                disabled: disabled,
                onChange: set
            )
        } else {
            let eff = model.showsModulation(p) ? model.effectiveValue(p, track: track) : nil
            // FILTER stepping through notes: a longer travel, about 6 points a note of the scale, with a tick on each.
            let notes = p == SC_P_FILTER && model.filterSnapsToNotes(track: track)
            let notesPerOctave = Float(sc_comb_scale_notes(Int32(model.value(SC_P_FILTER_KEY, track: track).rounded())))
            Knob(
                spec: spec,
                value: value,
                effective: eff,
                accent: disabled ? Theme.dim : accent,
                label: caption,
                valueText: disabled ? "OFF" : model.display(p, value),
                size: size,
                disabled: disabled,
                travel: notes ? 1_000 * notesPerOctave / 12 : 220,
                onChange: set
            )
            .sensoryFeedback(.selection, trigger: value) { _, _ in notes || spec.unit == SC_UNIT_NOTE }
        }
    }
}
