import SamplerCore
import SwiftUI

/// The LFO page's slots, LFO 1…4 (or ENV n): each with its live value as a bar and its destination. Tap to edit one,
/// double tap to switch it on or off.
struct ModSlotBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let accent = Theme.tracks[model.selectedTrack]
        let st = model.selectedState
        HStack(spacing: 6) {
            ForEach(0..<Int(SC_NUM_MODS), id: \.self) { slot in
                let selected = model.modSlot == slot
                let on = model.lfoIsOn(slot: slot)
                // An envelope (0…1) is drawn the way its DEPTH moves things: to the left when negative.
                let flip = model.envTrigger(slot: slot) != nil && model.value(model.modDepthParam(slot: slot)) < 0
                let value = on ? modValue(st, slot) * (flip ? -1 : 1) : 0
                VStack(spacing: 4) {
                    Text("\(model.envTrigger(slot: slot) == nil ? "LFO" : "ENV") \(slot + 1)")
                        .font(Theme.mono(10, weight: .semibold))
                    BipolarBar(value: value, color: accent)
                        .frame(height: 4)
                    Text(model.modDestName(slot: slot))
                        .font(Theme.mono(8))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Theme.dim)
                }
                // Switched off: greyed, like an effect on the FX rail.
                .foregroundStyle(on || selected ? Theme.text : Theme.dim)
                .opacity(on ? 1 : 0.45)
                .padding(6)
                .frame(maxWidth: .infinity)
                .segment(selected: selected)
                // Tap to edit it, double tap to switch it on / off.
                .gesture(TapOrDoubleTap { model.modSlot = slot } doubleTap: { model.toggleLFO(slot: slot) })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.modSlot = slot }
                .accessibilityAction(named: on ? "Turn off" : "Turn on") { model.toggleLFO(slot: slot) }
            }
        }
    }

    private func modValue(_ st: SCTrackState, _ slot: Int) -> Float {
        withUnsafeBytes(of: st.modValues) { $0.bindMemory(to: Float.self)[slot] }
    }
}
