import SamplerCore
import SwiftUI

/// FX page: the selected track's insert chain as a rail down the left, in the order the sound runs
/// through it (tap a block to edit it, double tap it to switch it on / off, hold and drag it to reorder), and the chosen effect's
/// controls beside it. Every effect has an ON switch (by its title) and the same MIX dial (dry → wet).
/// The rail and the settings scroll on their own, so in the half tray either can be scrolled
/// without moving the other out of view. Fills the height it is given (the tray's).
struct FXChain: View {
    @Environment(AppModel.self) private var model
    /// The tray's swipe-to-fold drag: a column takes it only while its content fits, since it would
    /// otherwise beat the column's scrolling.
    let trayDrag: AnyGesture<DragGesture.Value>
    @State private var railScrolls = false
    @State private var deviceScrolls = false

    /// Room around the rail inside its scroll view, so a lifted block's scale and shadow aren't clipped.
    private static let railInset: CGFloat = 6
    /// Space either side of the rule between the rail and the settings.
    private static let ruleGap: CGFloat = 10

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            column(scrolls: $railScrolls) {
                FXRail()
                    .frame(width: 96)
                    .padding(Self.railInset)
            }
            .frame(width: 96 + 2 * Self.railInset)
            // The inset reaches past the tray margin and the top, so the rail itself stays put.
            .padding(.leading, -Self.railInset)
            .padding(.top, 4 - Self.railInset)
            // Rail | settings, like the rule between the transport rows on the main page.
            Rule(axis: .vertical)
                .padding(.vertical, 4)
                .padding(.leading, Self.ruleGap - Self.railInset)
                .padding(.trailing, Self.ruleGap)
            // The effect's header stays put (title, ON switch and its sticky extras); its controls scroll under it.
            VStack(spacing: 0) {
                FXDeviceHeader(insert: model.fxSlot)
                    .padding(.top, 4)
                    .padding(.bottom, 14 - Knob.beadOverhang)
                    .contentShape(Rectangle())
                    .gesture(trayDrag)
                column(scrolls: $deviceScrolls) {
                    // Room for a top-row knob's bead at 12 o'clock, which pokes out above the knob: the scroll view
                    // would clip it under the header. Taken off the header's gap, so the knobs stay where they were.
                    FXDevice(insert: model.fxSlot)
                        .padding(.top, Knob.beadOverhang)
                        .padding(.bottom, 12)
                }
            }
        }
    }

    private func column<Content: View>(scrolls: Binding<Bool>, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            content()
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height + 0.5 } action: {
            scrolls.wrappedValue = $1
        }
        .gesture(trayDrag, including: scrolls.wrappedValue ? .subviews : .all)
    }
}

private struct FXRail: View {
    @Environment(AppModel.self) private var model
    /// The block lifted by a long press, the slot it would drop into, and how far it has moved.
    @State private var dragging: SCInsert?
    @State private var target = 0
    @State private var dragY: CGFloat = 0

    private static let blockHeight: CGFloat = 54
    private static let gap: CGFloat = 14
    private static let pitch: CGFloat = blockHeight + gap

    var body: some View {
        let order = model.fxOrder
        let shown = displayed(order)
        ZStack(alignment: .top) {
            // The signal path, top to bottom.
            Rectangle()
                .fill(Theme.line)
                .frame(width: 2)
                .padding(.vertical, 14)
            // Arrowheads on the line between blocks: the signal runs down, so the order matters.
            ForEach(0..<max(0, order.count - 1), id: \.self) { i in
                FlowArrow()
                    .fill(Theme.line)
                    .frame(width: 8, height: 5)
                    .offset(y: CGFloat(i) * Self.pitch + Self.blockHeight + (Self.gap - 5) / 2)
            }
            ForEach(order) { fx in
                let lifted = dragging == fx
                let slot = CGFloat(lifted ? order.firstIndex(of: fx)! : shown.firstIndex(of: fx)!)
                block(fx)
                    .shadow(color: .black.opacity(lifted ? 0.18 : 0.07), radius: lifted ? 6 : 1.5, y: lifted ? 3 : 1)
                    .scaleEffect(lifted ? 1.05 : 1)
                    .offset(y: slot * Self.pitch + (lifted ? dragY : 0))
                    .zIndex(lifted ? 1 : 0)
                    .gesture(HoldDrag { phase in reorder(fx, phase, order: order) })
                    // Both UIKit recognizers: a tap ends before the hold would begin.
                    .gesture(TapOrDoubleTap { model.fxSlot = fx } doubleTap: { model.toggleFX(fx) })
                    .modifier(BlockAccessibility(fx: fx, value: mixText(fx), selected: model.fxSlot == fx, on: model.fxIsOn(fx),
                                                 select: { model.fxSlot = fx }, toggle: { model.toggleFX(fx) },
                                                 move: { move(fx, by: $0, in: order) }))
            }
        }
        .frame(height: CGFloat(order.count) * Self.pitch - Self.gap, alignment: .top)
        .sensoryFeedback(.impact(weight: .medium), trigger: dragging) { _, new in new != nil }
        .sensoryFeedback(.selection, trigger: target)
    }

    private func block(_ fx: SCInsert) -> some View {
        let selected = model.fxSlot == fx
        let mix = model.effectiveValue(fx.mixParam) ?? model.value(fx.mixParam)
        let on = model.fxIsOn(fx)
        return HStack(spacing: 6) {
            GripDots()
                .fill(Theme.dim.opacity(selected ? 0.8 : 0.5))
                .frame(width: 5, height: 12)
            content(fx, selected: selected, mix: mix, on: on)
                // Switched off: greyed out (its MIX is kept for when it comes back on).
                .opacity(on ? 1 : 0.45)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: Self.blockHeight, maxHeight: Self.blockHeight)
        .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }

    private func content(_ fx: SCInsert, selected: Bool, mix: Float, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text(fx.shortTitle)
                    .font(Theme.Fonts.strong)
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
            BarMeter(fraction: Double(mix), fill: on ? Theme.tracks[model.selectedTrack] : Theme.dim,
                     track: selected ? Theme.padSelectedTrack : Theme.line)
                .frame(height: 4)
        }
    }

    /// Hold, then drag: the block follows the finger and the others close up around its new slot.
    private func reorder(_ fx: SCInsert, _ phase: HoldDrag.Phase, order: [SCInsert]) {
        switch phase {
        case .lifted:
            dragging = fx
            model.fxSlot = fx
            target = order.firstIndex(of: fx) ?? 0
            dragY = 0
        case .moved(let dy):
            guard dragging == fx else { return }
            dragY = dy
            let from = CGFloat(order.firstIndex(of: fx) ?? 0)
            let slot = Int(((from * Self.pitch + dragY) / Self.pitch).rounded())
            let clamped = max(0, min(order.count - 1, slot))
            if clamped != target {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { target = clamped }
            }
        case .dropped:
            drop(order: order)
        }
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

/// A rail block for VoiceOver: one button that selects the effect, with actions to switch it and move it.
private struct BlockAccessibility: ViewModifier {
    let fx: SCInsert
    let value: String
    let selected: Bool
    let on: Bool
    let select: () -> Void
    let toggle: () -> Void
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fx.title.capitalized)
            .accessibilityValue(value)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select() }
            .accessibilityAction(named: on ? "Turn off" : "Turn on") { toggle() }
            .accessibilityAction(named: "Move up") { move(-1) }
            .accessibilityAction(named: "Move down") { move(1) }
    }
}

/// A 2 × 3 grid of dots: the usual "grab here" mark, saying the block can be held and moved.
private struct GripDots: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let d = min(rect.width / 2, rect.height / 3) * 0.75
        for col in 0..<2 {
            for row in 0..<3 {
                let cx = rect.minX + rect.width * (CGFloat(col) + 0.5) / 2
                let cy = rect.minY + rect.height * (CGFloat(row) + 0.5) / 3
                p.addEllipse(in: CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d))
            }
        }
        return p
    }
}

/// A small downward arrowhead on the signal line.
private struct FlowArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// The chosen effect's own controls under its header (`FXDeviceHeader`; two columns, filled from the left) and its MIX dial, straight
/// on the tray (unboxed). With one or two settings, MIX sits centred underneath them; with three or
/// more, it takes the next cell of the grid (the fourth of a 2 × 2 one, next to the lower setting).
/// A wide control (the pitch doubler's direction) takes a full row.
private struct FXDevice: View {
    @Environment(AppModel.self) private var model
    let insert: SCInsert

    private static let knobSize: CGFloat = 72

    var body: some View {
        let params = insert.params
        let shown = model.shownParams(insert)
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        VStack(alignment: .leading, spacing: 14) {
            if params.count >= 3 {
                Grid(horizontalSpacing: 8, verticalSpacing: 14) {
                    ForEach(insert.rows, id: \.first!.rawValue) { row in
                        GridRow {
                            if row.count == 1 && Page.columnSpan(row[0]) > 1 {
                                ParamControl(param: row[0], size: Self.knobSize)
                                    .gridCellColumns(2)
                            } else {
                                ForEach(row, id: \.rawValue) { cell in
                                    self.cell(cell, shown: shown)
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        }
                    }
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

    /// A grid cell: whichever of its settings is shown, else an invisible stand-in that keeps the cell's size, so the
    /// grid never shifts as settings come and go.
    @ViewBuilder private func cell(_ cell: SCParamID, shown: [SCParamID]) -> some View {
        if cell == insert.mixParam {
            ParamControl(param: cell, size: Self.knobSize)
        } else if let p = SCInsert.alternatives(cell).first(where: shown.contains) {
            ParamControl(param: p, size: Self.knobSize)
        } else {
            ParamControl(param: cell, size: Self.knobSize)
                .hidden()
                .accessibilityHidden(true)
        }
    }
}

/// The top of the chosen effect's panel, which stays put while its controls scroll: the title, centred, with the
/// effect's ON switch at the right, then anything the effect wants always in view (`extras`).
private struct FXDeviceHeader: View {
    @Environment(AppModel.self) private var model
    let insert: SCInsert

    var body: some View {
        let on = model.fxIsOn(insert)
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .trailing) {
                Text(insert.title)
                    .font(Theme.mono(12, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(on ? Theme.text : Theme.dim)
                    .frame(maxWidth: .infinity)
                Toggle(insert.title.capitalized, isOn: Binding(get: { on }, set: { model.set(insert.onParam, $0 ? 1 : 0) }))
                    .toggleStyle(CellSwitchStyle(accent: Theme.tracks[model.selectedTrack]))
                    .frame(width: 56, height: 34)
            }
            extras(on: on)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Each effect's sticky items, under the title row (none for most).
    @ViewBuilder private func extras(on: Bool) -> some View {
        switch insert {
        case SC_FX_COMP:
            GainReductionMeter(track: model.selected, on: on, accent: Theme.tracks[model.selectedTrack])
        default:
            EmptyView()
        }
    }
}

/// The compressor's gain reduction now: a bar that grows from the left as it takes more off (to 24 dB), and the
/// amount. Read here so that only the meter redraws as it moves.
private struct GainReductionMeter: View {
    let track: TrackTelemetry
    let on: Bool
    let accent: Color

    private static let range: Float = 24

    var body: some View {
        let db = on ? track.compReduction : 0
        HStack(spacing: 8) {
            Text("GAIN REDUCTION")
                .font(Theme.Fonts.strong)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Theme.dim)
            BarMeter(fraction: Double(db / Self.range), fill: accent)
                .frame(height: 6)
            Text(db >= 0.05 ? String(format: "−%.1f dB", db) : "0 dB")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.dim)
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Gain reduction")
        .accessibilityValue(String(format: "%.1f decibels", db))
    }
}

/// Hold a moment, then drag. A UIKit long press rather than SwiftUI's LongPressGesture + DragGesture,
/// which would stop the rail's scroll view from scrolling when a swipe starts on a block: this one
/// lets a quick swipe go to the scroll view and only takes the touch once the hold is recognised.
private struct HoldDrag: UIGestureRecognizerRepresentable {
    enum Phase {
        case lifted
        case moved(CGFloat) // vertical distance from where the hold began, in points
        case dropped        // released, or the system took the touch
    }

    let onPhase: (Phase) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.25
        return g
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let y = context.converter.location(in: .global).y
        switch recognizer.state {
        case .began:
            context.coordinator.startY = y
            onPhase(.lifted)
        case .changed:
            onPhase(.moved(y - context.coordinator.startY))
        case .ended, .cancelled, .failed:
            onPhase(.dropped)
        default:
            break
        }
    }

    final class Coordinator {
        var startY: CGFloat = 0
    }
}
