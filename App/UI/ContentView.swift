import SamplerCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    /// Bottom of the track pads in the content area: the tall tray stops just under them.
    @State private var padsBottom: CGFloat = 0
    /// Height of the transport row under the waveform: the tray slides over them.
    @State private var transportHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let full = geo.size.height
            let half = (full * 0.5).rounded()
            let tall = max(half, full - padsBottom - 12)
            let trayTall = model.trayIsTall
            let trayHeight = model.trayOpen
                ? PageTray.height(rest: trayTall ? tall : half, drag: model.trayDrag)
                : 0
            ZStack(alignment: .bottom) {
                // The rising tray slides over the transport rows, which stay put; once its top
                // reaches the waveform it squeezes the waveform, so that stays in view above the
                // half tray. The tall tray (MIX) covers all up to the pads.
                VStack(spacing: 12) {
                    HeaderBar()
                    TrackPads()
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: {
                            padsBottom = $0
                        }
                    WaveformView()
                        .frame(minHeight: 60, maxHeight: .infinity) // squeezed by the tray
                        // Covered by the tall tray, so hidden: its calipers' square corners would
                        // show past the tray's rounded top corners.
                        .opacity(model.trayOpen && trayTall ? 0 : 1)
                        .modifier(TrayClearance(trayHeight: trayHeight, limit: half, covered: transportHeight + 24))
                    TransportBar()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            transportHeight = $0
                        }
                        // Under the tray: out of reach of taps and VoiceOver.
                        .allowsHitTesting(!model.trayOpen)
                        .accessibilityHidden(model.trayOpen)
                }
                .padding(.bottom, 12) // same as the gap above the transport
                // Tapping off the tray (anywhere on the recorder that isn't a control) folds it.
                .contentShape(Rectangle())
                .onTapGesture { model.closeTray() }

                if model.trayOpen {
                    PageTray(half: half, tall: tall)
                        // A new tray per opening, never a revival of one still sliding away
                        // (a revived tray pops in controls added since instead of sliding them up).
                        .id(model.trayOpenings)
                        .transition(.move(edge: .bottom))
                        // A view leaving a ZStack loses its place in the stack unless pinned, and
                        // would slide away underneath the recorder.
                        .zIndex(1)
                }
            }
            .coordinateSpace(.named(Self.space))
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .clipped() // the tray slides in from behind the tab bar
        .safeAreaInset(edge: .bottom, spacing: 0) { PageTabs() }
        .background(Theme.background.ignoresSafeArea())
    }

    private static let space = "content"
}

/// Lifts the waveform's bottom to 12pt above the tray's top edge once the tray rises past the
/// rows under the waveform (`covered`, from the screen's bottom to the waveform's bottom). Only
/// up to the half tray (`limit`): pulled higher, the tray covers the waveform instead.
///
/// Animatable, so the lift is worked out from the tray's height on every frame of the tray's
/// spring: the waveform stays still while the tray covers the transport, then moves with the
/// tray's edge. (Animating the lift itself would start squeezing the waveform at once.) The tray
/// slides in by `.move(edge: .bottom)` under the same spring, so the two edges stay together.
private struct TrayClearance: ViewModifier, Animatable {
    var trayHeight: CGFloat
    let limit: CGFloat
    let covered: CGFloat

    nonisolated var animatableData: CGFloat {
        get { trayHeight }
        set { trayHeight = newValue }
    }

    func body(content: Content) -> some View {
        content.padding(.bottom, max(0, min(trayHeight, limit) + 12 - covered))
    }
}

/// The tray's height, as an animatable frame: re-laid out on every frame of a height change.
private struct TrayFrame: ViewModifier, Animatable {
    var height: CGFloat

    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(height: height, alignment: .top)
    }
}

/// The selected page's controls, in a tray that rises out of the tab bar over the recorder. Its height is fixed by the page: half the screen, or up to
/// just under the track pads for MIX (`Page.tallTray`). Folds when swiped down (a drag anywhere on
/// it that isn't a control), when tapped off, or when its tab (or the tempo pad) is pressed again.
struct PageTray: View {
    @Environment(AppModel.self) private var model
    let half: CGFloat
    let tall: CGFloat

    /// The tray's height resting at `rest` and dragged by `drag` (positive = down): it follows
    /// the finger down, and pulled up only gives a little.
    static func height(rest: CGFloat, drag: CGFloat) -> CGFloat {
        let pulled = rest - drag
        return pulled > rest ? rest + (pulled - rest) * 0.2 : max(0, pulled)
    }

    var body: some View {
        let rest = model.trayIsTall ? tall : half
        let height = Self.height(rest: rest, drag: model.trayDrag)
        ZStack(alignment: .top) {
            pageContents(rest: rest)
                // Each page's contents are their own, swapped at once: a page leaving with the
                // default fade would stay put where it last was while the tray moves under it.
                .id(model.page)
                .transition(.identity)
        }
        .padding(.horizontal, 14)
        .padding(.top, 40) // room for the grab handle
        .frame(maxWidth: .infinity)
        // Laid out at the tray's height on every frame of its spring, so a page swapped in as it
        // grows or shrinks (MIX ⇄ the half pages) rides its top edge instead of popping in at
        // where it will end up.
        .modifier(TrayFrame(height: height))
        .background(Theme.bar, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        // Grab handle, drawn over the tray's contents: a tall strip so the tray is easy to catch
        // and drag by its top edge.
        .overlay(alignment: .top) {
            Capsule()
                .fill(Theme.line)
                .frame(width: 40, height: 5)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .top)
                .contentShape(Rectangle())
                .gesture(swipe(rest: rest))
        }
        .contentShape(Rectangle())
        // Controls keep their own gestures; a vertical drag anywhere else swipes the tray. The FX
        // page routes the drag itself (see `pageContents`), so here it is left to the tray's contents.
        .gesture(swipe(rest: rest), including: model.page == .fx ? .subviews : .all)
        .padding(.horizontal, -14) // edge to edge, past the screen's side padding
    }

    private func pageContents(rest: CGFloat) -> some View {
        let page = model.page
        return VStack(spacing: 12) {
            if page == .source { ModeBar() }
            if page == .mod { ModSlotBar() }
            if page == .master { MixTabBar() }
            if page == .fx {
                // Its effect rail and settings each scroll on their own. A drag on the tray would
                // win over their scrolling, so a column only moves the tray while it has nothing
                // to scroll; the top strip always does.
                FXChain(trayDrag: AnyGesture(swipe(rest: rest)))
            } else {
                // Scrolls when a page is taller than the tray; knobs keep their drags.
                ScrollView {
                    PageControls()
                        .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
            }
        }
    }

    private func swipe(rest: CGFloat) -> some Gesture<DragGesture.Value> {
        // Measured on screen: the tray's own frame moves with the finger as it's dragged.
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { model.trayDrag = $0.translation.height }
            .onEnded { g in
                // Where the tray would come to rest with the swipe's momentum.
                let landing = rest - g.predictedEndTranslation.height
                if landing < rest * 0.6 {
                    model.closeTray() // slides away from where the finger left it
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
                        model.trayDrag = 0 // springs back to its height
                    }
                }
            }
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model
    /// The audio error being shown in an alert; nothing about audio is shown in the header itself.
    @State private var audioError: String?
    @State private var micAlert = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Room taken by an iPad window's controls at the header's leading end (0 elsewhere).
    @State private var corner = CornerInset()

    private struct ErrorWatch: Equatable {
        let status: AudioEngine.Status
        let active: Bool
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                // No logo where a window's controls sit over the header's leading end: they take its place.
                if corner.leading == 0 {
                    SpoolLogo()
                        .frame(height: 15)
                    Text("SPOOL")
                        .font(Theme.mono(18, weight: .bold))
                        .tracking(4)
                }
            }
            .fixedSize()
            // Each alert on its own view: two on one view don't both work.
            .onChange(of: model.micDenied, initial: true) { _, denied in
                // Not right after "Don't Allow" on iOS's own prompt: from the next launch on.
                micAlert = denied && !model.micAskedThisLaunch
            }
            .alert("No Microphone Access", isPresented: $micAlert) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Spool doesn't have permission to use the microphone. To enable recording with the microphone, allow microphone for Spool in Settings.")
            }
            Spacer()
            CpuMeter()
            ProjectButton()
            TempoPad()
        }
        // Clear of an iPad window's controls, which sit over the header's leading end when the window is narrower
        // than the content column, so the buttons on the right never slide under them.
        .padding(.leading, corner.leading)
        .background(CornerInsetReader { corner = $0 })
        .task(id: ErrorWatch(status: model.audioStatus, active: scenePhase == .active)) {
            // A failure pops up only once the app is in the foreground and it has lasted a moment: coming back from
            // the background, the engine fails until iOS hands the mic back, and recovers a moment later. A recovery
            // takes it away.
            guard case .failed(let msg) = model.audioStatus else { audioError = nil; return }
            guard scenePhase == .active, audioError == nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            audioError = msg
        }
        .alert("Audio Error", isPresented: Binding(
            get: { audioError != nil },
            set: { if !$0 { audioError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(audioError ?? "")
        }
    }
}

struct LevelMeter: View {
    let level: Float
    let color: Color
    var track: Color = Theme.line

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(level > 0.95 ? Theme.record : color)
                    .frame(width: geo.size.width * CGFloat(min(1, sqrt(max(0, level)))))
            }
        }
    }
}

/// Page selector docked at the bottom of the screen, in the thumb zone: an icon and a name per
/// page. A tab opens its page in the tray (or folds the tray if that page is up); the shown page's
/// tab is filled like a lit PLAY button (deep sand in light mode, bone in dark mode).
struct PageTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases) { page in
                Button {
                    model.tapPage(page)
                } label: {
                    tab(page)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title(mode: model.mode))
                .accessibilityAddTraits(isShown(page) ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .frame(maxWidth: 720)
        // As wide as the tray above it (the content column), not the screen.
        .background(Theme.bar.ignoresSafeArea(edges: .bottom))
        .frame(maxWidth: .infinity)
    }

    private func tab(_ page: Page) -> some View {
        let selected = isShown(page)
        return VStack(spacing: 4) {
            icon(page)
                .frame(width: 24, height: 24)
            Text(page.title(mode: model.mode))
                .font(Theme.mono(11, weight: .bold))
                .tracking(1)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .foregroundStyle(selected ? Theme.onTransportLit : Theme.dim)
        .background(selected ? Theme.transportLit : Color.clear, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
    }

    /// Highlighted only while the tray is up showing this page.
    private func isShown(_ page: Page) -> Bool { model.trayOpen && model.page == page }

    @ViewBuilder private func icon(_ page: Page) -> some View {
        switch page {
        case .source:
            // The current source mode's own icon (reel, slices, grains).
            Image(model.mode.iconName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        case .mod:
            LFOShapeView(shape: 0, lineWidth: 2.2) // one sine cycle
                .frame(width: 24, height: 14)

        default:
            Image(systemName: page.systemImage)
                .font(.system(size: 19, weight: .semibold))
        }
    }
}

/// The controls of the current page: the FX chain, the MIX page, or a plain knob grid.
struct PageControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.page {
        case .fx: EmptyView() // shown by the tray itself, outside this page's scroll view
        case .master: MixPage().padding(.top, 4)
        default: knobs
        }
    }

    @ViewBuilder private var knobs: some View {
        let sections = model.page == .mod ? model.modSections : model.page.sections(mode: model.mode, modSlot: model.modSlot)
        if sections.isEmpty && model.page == .source {
            Text("Plays straight from the tape head.\nShape it on the TAPE page, or switch to CHOP or GRAIN above.")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
        }
        VStack(alignment: .leading, spacing: 20) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let title = section.title {
                        Text(title)
                            .font(Theme.mono(10, weight: .bold))
                            .tracking(2)
                            .foregroundStyle(Theme.dim)
                    }
                    KnobGrid(params: section.params)
                }
            }
        }
        .padding(.top, 4)
    }
}

/// Four columns of knobs; a few controls (`Page.columnSpan`) take two columns.
struct KnobGrid: View {
    let params: [SCParamID]

    var body: some View {
        ColumnsLayout(columns: 4, horizontalSpacing: 8, verticalSpacing: 14) {
            ForEach(params, id: \.rawValue) { p in
                ParamControl(param: p)
                    .layoutValue(key: ColumnSpan.self, value: Page.columnSpan(p))
            }
        }
    }
}

/// How many columns a view takes in a `ColumnsLayout`.
struct ColumnSpan: LayoutValueKey {
    static let defaultValue = 1
}

/// Equal-width columns filling the offered width, packed row by row; a view that doesn't fit in what's left of a
/// row starts the next. Column widths come from the width alone (unlike `Grid`, whose columns can grow past the
/// screen when a spanning cell sits above a part-filled row), so the layout never gets wider than offered.
struct ColumnsLayout: Layout {
    var columns: Int
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    private struct Cell {
        let index: Int
        let column: Int
        let span: Int
    }

    private func rows(_ subviews: Subviews) -> [[Cell]] {
        var rows: [[Cell]] = [[]]
        var used = 0
        for (i, view) in subviews.enumerated() {
            let span = min(columns, max(1, view[ColumnSpan.self]))
            if used + span > columns { rows.append([]); used = 0 }
            rows[rows.count - 1].append(Cell(index: i, column: used, span: span))
            used += span
        }
        return rows.filter { !$0.isEmpty }
    }

    private func unit(_ width: CGFloat) -> CGFloat {
        max(0, (width - horizontalSpacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    private func cellWidth(_ span: Int, unit: CGFloat) -> CGFloat {
        unit * CGFloat(span) + horizontalSpacing * CGFloat(span - 1)
    }

    private func rowHeight(_ row: [Cell], _ subviews: Subviews, unit: CGFloat) -> CGFloat {
        row.map { subviews[$0.index].sizeThatFits(ProposedViewSize(width: cellWidth($0.span, unit: unit), height: nil)).height }
            .max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let u = unit(width)
        let rows = rows(subviews)
        let heights = rows.map { rowHeight($0, subviews, unit: u) }
        return CGSize(width: width, height: heights.reduce(0, +) + verticalSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let u = unit(bounds.width)
        var y = bounds.minY
        for row in rows(subviews) {
            let height = rowHeight(row, subviews, unit: u)
            for cell in row {
                let w = cellWidth(cell.span, unit: u)
                let x = bounds.minX + CGFloat(cell.column) * (u + horizontalSpacing)
                subviews[cell.index].place(at: CGPoint(x: x + w / 2, y: y),
                                           anchor: .top,
                                           proposal: ProposedViewSize(width: w, height: height))
            }
            y += height + verticalSpacing
        }
    }
}

/// The tempo and time signature, with a light per beat that follows the clock while it runs (the metronome icon
/// filled while the click sounds, and flipping on each beat). Sits in the header beside the project button; opens and
/// folds the MIX tray on its CLOCK tab.
struct TempoPad: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let c = model.clock
        let beats = Int(sc_meter_beats(Int32(model.value(SC_G_METER).rounded())))
        let shown = model.clockShown
        Button { model.showClock() } label: {
            HStack(spacing: 6) {
                Image(systemName: c.clicking != 0 ? "metronome.fill" : "metronome")
                    .font(.system(size: 12, weight: .semibold))
                    // Mirrored on every other beat while the clock runs, so the arm swings in time. Counted across
                    // bars, so odd meters keep alternating over the barline.
                    .scaleEffect(x: c.running != 0 && (Int(c.bar) * Int(c.beatsPerBar) + Int(c.beat)) % 2 == 1 ? -1 : 1)
                VStack(spacing: 3) {
                    // Sized for a three-digit tempo (hidden template), so the pad doesn't shrink going below 100.
                    Text("000 · \(model.meterText)")
                        .hidden()
                        .overlay {
                            Text("\(Int(model.value(SC_G_TEMPO).rounded())) · \(model.meterText)")
                                .fixedSize()
                        }
                        .font(Theme.mono(10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                    BeatLights(count: beats, current: c.running != 0 ? Int(c.beat) : nil,
                               lit: Theme.text, unlit: Theme.line)
                }
            }
            .foregroundStyle(Theme.global)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tempo \(Int(model.value(SC_G_TEMPO).rounded())) BPM, \(model.meterText)")
        .accessibilityHint(shown ? "Closes the clock settings" : "Opens the clock settings")
    }
}

/// A light per beat of the bar; the current beat's is lit, the downbeat's is wider.
private struct BeatLights: View {
    let count: Int
    let current: Int?
    var lit: Color = Theme.text
    var unlit: Color = Theme.line

    var body: some View {
        HStack(spacing: count > 8 ? 2 : 3) {
            ForEach(0..<count, id: \.self) { b in
                Capsule()
                    .fill(b == current ? lit : unlit)
                    .frame(width: b == 0 ? 9 : 5, height: 5)
            }
        }
    }
}

/// A knob, or a selector for choice params, coloured by whom the param belongs to.
struct ParamControl: View {
    @Environment(AppModel.self) private var model
    let param: SCParamID
    var size: CGFloat = 62

    var body: some View {
        // A switched-off effect or LFO greys its controls but leaves them adjustable.
        let off = model.isSwitchedOff(param)
        control
            .saturation(off ? 0 : 1)
            .opacity(off ? 0.4 : 1)
            .animation(.easeOut(duration: 0.15), value: off)
    }

    @ViewBuilder private var control: some View {
        let p = model.shownParam(param)
        let spec = model.spec(p)
        let value = model.value(p)
        let accent = spec.isGlobal ? Theme.global : Theme.tracks[model.selectedTrack]
        if p == SC_P_FILTER_KEY {
            KeySelector(accent: accent, height: size)
        } else if spec.isOnOff {
            ParamSwitch(spec: spec, isOn: value > 0.5, accent: accent, label: spec.shortName,
                        disabled: model.isDisabled(p), height: size) { model.set(p, $0 ? 1 : 0) }
        } else if spec.unit == SC_UNIT_CHOICE {
            ChoiceSelector(
                spec: spec,
                value: value,
                accent: accent,
                label: spec.shortName,
                optionLabel: { model.display(p, Float($0)) },
                groups: Page.isModDestParam(p) ? Page.modDestGroups(mode: model.mode, slot: Page.modSlot(of: p)) : nil,
                offered: model.offeredChoices(p),
                style: Page.columnSpan(p) > 1 ? .split : .dropdown,
                disabled: model.isDisabled(p)
            ) { model.set(p, $0) }
        } else {
            let eff = model.showsModulation(p) ? model.effectiveValue(p) : nil
            let disabled = model.isDisabled(p)
            // FILTER stepping through notes: a longer travel, about 6 points a note of the scale, with a tick on each.
            let notes = p == SC_P_FILTER && model.filterSnapsToNotes()
            let notesPerOctave = Float(sc_comb_scale_notes(Int32(model.value(SC_P_FILTER_KEY).rounded())))
            Knob(
                spec: spec,
                value: value,
                effective: eff,
                accent: disabled ? Theme.dim : accent,
                label: spec.shortName,
                valueText: disabled ? "OFF" : model.display(p, value),
                size: size,
                disabled: disabled,
                travel: notes ? 1_000 * notesPerOctave / 12 : 220
            ) { model.set(p, $0) }
            .sensoryFeedback(.selection, trigger: value) { _, _ in notes || spec.unit == SC_UNIT_NOTE }
        }
    }
}

/// Source mode selector, shown on the source page: LOOP · CHOP · GRAIN.
struct ModeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SCPlayMode.all, id: \.rawValue) { mode in
                let selected = model.mode == mode
                Button {
                    model.setMode(mode)
                } label: {
                    HStack(spacing: 6) {
                        Image(mode.iconName)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                        Text(mode.title)
                            .font(Theme.mono(10, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(selected ? Theme.text : Theme.dim)
                    .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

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
                .background(selected ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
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

struct BipolarBar: View {
    let value: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let half = w / 2
            let x = CGFloat(max(-1, min(1, value))) * half
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Rectangle()
                    .fill(color)
                    .frame(width: abs(x), height: geo.size.height)
                    .offset(x: x >= 0 ? half : half + x)
            }
        }
    }
}

