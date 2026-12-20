import PlatformUI
import SamplerCore
import SwiftUI

/// The LFO page's slots, LFO 1…4 (or ENV n, SEQ n): each with its live value as a bar and its destination. Tap to edit one,
/// double tap to switch it on or off.
struct ModSlotBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let accent = Theme.tracks[model.selectedTrack]
        HStack(spacing: 6) {
            ForEach(0..<Int(SC_NUM_MODS), id: \.self) { slot in
                let selected = model.nav.modSlot == slot
                let on = model.lfoIsOn(slot: slot)
                // An envelope (0…1) is drawn the way its DEPTH moves things: to the left when negative.
                let flip = model.envTrigger(slot: slot) != nil && model.value(model.modDepthParam(slot: slot)) < 0
                VStack(spacing: 4) {
                    Text("\(Self.typeTag(model.modType(slot: slot))) \(slot + 1)")
                        .font(Theme.Fonts.button)
                    ModSlotLevel(track: model.selected, slot: slot, on: on, flip: flip, color: accent)
                        .frame(height: 4)
                    Text(model.modDestName(slot: slot))
                        .font(Theme.Fonts.axis)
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
                .gesture(TapOrDoubleTap { model.nav.modSlot = slot } doubleTap: { model.toggleLFO(slot: slot) })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.nav.modSlot = slot }
                .accessibilityAction(named: on ? "Turn off" : "Turn on") { model.toggleLFO(slot: slot) }
            }
        }
    }
}

extension ModSlotBar {
    /// A slot's name in the bar: LFO n, ENV n or SEQ n.
    static func typeTag(_ type: SCModType) -> String {
        switch type {
        case SC_MOD_TYPE_ENV: "ENV"
        case SC_MOD_TYPE_SEQ: "SEQ"
        default: "LFO"
        }
    }
}

/// A mod slot's value now, read here so that only its bar redraws as it moves.
private struct ModSlotLevel: View {
    let track: TrackTelemetry
    let slot: Int
    let on: Bool
    /// An envelope (0…1) is drawn the way its DEPTH moves things: to the left when negative.
    let flip: Bool
    let color: Color

    var body: some View {
        BipolarBar(value: on ? track.modValues[slot] * (flip ? -1 : 1) : 0, color: color)
    }
}
