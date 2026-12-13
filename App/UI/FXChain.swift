import SamplerCore
import SwiftUI

/// FX page: the selected track's insert chain as a rail down the left, in the order the sound runs
/// through it (tap a block to edit it, hold and drag it to reorder), and the chosen effect's
/// controls beside it. Every effect has the same MIX dial (dry → wet, 0 = off).
struct FXChain: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            FXRail()
                .frame(width: 96)
            FXDevice(insert: model.fxSlot)
        }
    }
}

private struct FXRail: View {
    @Environment(AppModel.self) private var model
    /// The block lifted by a long press, the slot it would drop into, and how far it has moved.
    @State private var dragging: SCInsert?
    @State private var target = 0
    @State private var dragY: CGFloat = 0
    /// Resets if the system takes the touch (e.g. the tray scrolls), so no block stays lifted.
    @GestureState private var pressing = false

    private static let blockHeight: CGFloat = 50
    private static let pitch: CGFloat = blockHeight + 6

    var body: some View {
        let order = model.fxOrder
        let shown = displayed(order)
        ZStack(alignment: .top) {
            // The signal path, top to bottom.
            Rectangle()
                .fill(Theme.line)
                .frame(width: 2)
                .padding(.vertical, 14)
            ForEach(order) { fx in
                let lifted = dragging == fx
                let slot = CGFloat(lifted ? order.firstIndex(of: fx)! : shown.firstIndex(of: fx)!)
                block(fx)
                    .scaleEffect(lifted ? 1.05 : 1)
                    .offset(y: slot * Self.pitch + (lifted ? dragY : 0))
                    .zIndex(lifted ? 1 : 0)
                    .highPriorityGesture(reorder(fx, order: order))
                    // Alongside the hold-to-drag, which would otherwise swallow a quick tap.
                    .simultaneousGesture(TapGesture().onEnded { model.fxSlot = fx })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(fx.title.capitalized)
                    .accessibilityValue(mixText(fx))
                    .accessibilityAddTraits(model.fxSlot == fx ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { model.fxSlot = fx }
                    .accessibilityAction(named: "Move up") { move(fx, by: -1, in: order) }
                    .accessibilityAction(named: "Move down") { move(fx, by: 1, in: order) }
            }
        }
        .frame(height: CGFloat(order.count) * Self.pitch - 6, alignment: .top)
        .sensoryFeedback(.impact(weight: .medium), trigger: dragging) { _, new in new != nil }
        .sensoryFeedback(.selection, trigger: target)
        .onChange(of: pressing) { _, now in
            if !now { drop(order: model.fxOrder) }
        }
    }

    private func block(_ fx: SCInsert) -> some View {
        let selected = model.fxSlot == fx
        let mix = model.effectiveValue(fx.mixParam) ?? model.value(fx.mixParam)
        let on = model.fxIsOn(fx)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text(fx.title)
                    .font(Theme.mono(9, weight: .bold))
                    .foregroundStyle(on || selected ? Theme.text : Theme.dim)
                Spacer(minLength: 0)
                if !on {
                    Text("OFF")
                        .font(Theme.mono(8, weight: .semibold))
                        .foregroundStyle(Theme.dim)
                }
            }
            .lineLimit(1)
            // MIX as a bar: the same amount as the effect's MIX dial.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(selected ? Theme.padSelectedTrack : Theme.line)
                    Capsule()
                        .fill(Theme.tracks[model.selectedTrack])
                        .frame(width: geo.size.width * CGFloat(max(0, min(1, mix))))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: Self.blockHeight, maxHeight: Self.blockHeight)
        .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }

    /// Hold, then drag: the block follows the finger and the others close up around its new slot.
    private func reorder(_ fx: SCInsert, order: [SCInsert]) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($pressing) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if dragging == nil {
                    dragging = fx
                    model.fxSlot = fx
                    target = order.firstIndex(of: fx) ?? 0
                }
                dragY = drag?.translation.height ?? 0
                let from = CGFloat(order.firstIndex(of: fx) ?? 0)
                let slot = Int(((from * Self.pitch + dragY) / Self.pitch).rounded())
                let clamped = max(0, min(order.count - 1, slot))
                if clamped != target {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { target = clamped }
                }
            }
            .onEnded { _ in drop(order: order) }
    }

    /// The chain as it would be if the lifted block dropped now.
    private func displayed(_ order: [SCInsert]) -> [SCInsert] {
        guard let fx = dragging, let from = order.firstIndex(of: fx) else { return order }
        var shown = order
        shown.remove(at: from)
        shown.insert(fx, at: min(target, shown.count))
        return shown
    }

    private func drop(order: [SCInsert]) {
        guard dragging != nil else { return }
        let next = displayed(order)
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            if next != order { model.setFXOrder(next) }
            dragging = nil
            dragY = 0
        }
    }

    private func move(_ fx: SCInsert, by delta: Int, in order: [SCInsert]) {
        guard let i = order.firstIndex(of: fx), order.indices.contains(i + delta) else { return }
        var next = order
        next.swapAt(i, i + delta)
        model.setFXOrder(next)
    }

    private func mixText(_ fx: SCInsert) -> String {
        let mix = model.value(fx.mixParam)
        return model.fxIsOn(fx) ? "Mix \(model.display(fx.mixParam, mix))" : "Off"
    }
}

/// The chosen effect's own controls (two columns, filled from the left) and its MIX dial, straight
/// on the tray (unboxed). With one or two settings, MIX sits centred underneath them; with three,
/// it fills the fourth cell of the 2 × 2 grid, next to the lower setting.
private struct FXDevice: View {
    let insert: SCInsert

    private static let knobSize: CGFloat = 84

    var body: some View {
        let params = insert.params
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        VStack(alignment: .leading, spacing: 14) {
            Text(insert.title)
                .font(Theme.mono(12, weight: .bold))
                .tracking(2)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity)
            if params.count >= 3 {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(params + [insert.mixParam], id: \.rawValue) { ParamControl(param: $0, size: Self.knobSize) }
                }
            } else {
                VStack(spacing: 14) {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(params, id: \.rawValue) { ParamControl(param: $0, size: Self.knobSize) }
                    }
                    ParamControl(param: insert.mixParam, size: Self.knobSize)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
