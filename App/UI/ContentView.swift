import SamplerCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    /// Whether the tray is pulled up to its tall height (kept between openings).
    @State private var trayExpanded = false
    /// Bottom of the track pads in the content area: the tall tray stops just under them.
    @State private var padsBottom: CGFloat = 0
    /// Height of the transport rows under the waveform: the half tray covers them.
    @State private var transportHeight: CGFloat = 0
    /// The tray's drag in progress. Kept here rather than in the tray: a tray dismissed by a
    /// swipe can be revived mid-transition when reopened, still carrying the old offset.
    @State private var trayDrag: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let full = geo.size.height
            let half = (full * 0.5).rounded()
            let tall = max(half, full - padsBottom - 12)
            ZStack(alignment: .bottom) {
                // The recorder shrinks the waveform so it stays in view above the half tray, which
                // covers the transport rows; pulled up tall, the tray covers all up to the pads.
                VStack(spacing: 12) {
                    HeaderBar()
                    TrackPads()
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: {
                            padsBottom = $0
                        }
                    WaveformView()
                        .frame(minHeight: 60, maxHeight: .infinity) // squeezed by the half tray
                        // Covered by the tall tray, so hidden: its calipers' square corners would
                        // show past the tray's rounded top corners.
                        .opacity(model.trayOpen && trayExpanded ? 0 : 1)
                    VStack(spacing: 12) {
                        TransportBar()
                        // Below the selected track's transport: play/stop for every track.
                        Rectangle()
                            .fill(Theme.line.opacity(0.3))
                            .frame(height: 1)
                        MasterTransport()
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        transportHeight = $0
                    }
                    // Under the tray, so hidden: their tops would show in the gap above it.
                    .opacity(model.trayOpen ? 0 : 1)
                }
                .padding(.bottom, 12) // same as the gap above the transport
                // Lifts the waveform's bottom to 12pt above the half tray's top edge, the same as the
                // gap above it (the recorder's 12pt bottom padding and 12pt spacing sit under the
                // tray too, hence the 12).
                .padding(.bottom, model.trayOpen ? max(0, half - transportHeight - 12) : 0)
                // Tapping off the tray (anywhere on the recorder that isn't a control) folds it.
                .contentShape(Rectangle())
                .onTapGesture { model.closeTray() }

                if model.trayOpen {
                    PageTray(half: half, tall: tall, expanded: $trayExpanded, drag: $trayDrag)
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
        // Every opening starts at rest, whatever the last swipe left behind.
        .onChange(of: model.trayOpen) { _, open in
            if open { trayDrag = 0 }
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

/// The selected page's controls, in a tray that rises out of the tab bar over the recorder. It
/// rests at half the screen or pulled up to just under the track pads; drag anywhere on it that
/// isn't a control to move between the two. Folds when swiped down, when tapped off, or when its
/// tab is pressed again.
struct PageTray: View {
    @Environment(AppModel.self) private var model
    let half: CGFloat
    let tall: CGFloat
    @Binding var expanded: Bool
    /// Vertical drag in progress (points, positive = down).
    @Binding var drag: CGFloat

    var body: some View {
        let rest = expanded ? tall : half
        // Follows the finger; past the tall height it only gives a little.
        let pulled = rest - drag
        let height = pulled > tall ? tall + (pulled - tall) * 0.2 : max(0, pulled)
        VStack(spacing: 12) {
            if model.page == .source { ModeBar() }
            if model.page == .mod { ModSlotBar() }
            if model.page == .fx { ScopeLegend() }
            // Scrolls when a page (e.g. FX) is taller than the tray; knobs keep their drags.
            ScrollView {
                PageControls()
                    .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 14)
        .padding(.top, 40) // room for the grab handle
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .background(Theme.bar, in: UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
        // Grab handle, drawn over the tray's contents: a tall strip so the tray is easy to catch
        // and drag by its top edge.
        .overlay(alignment: .top) {
            Capsule()
                .fill(Theme.line)
                .frame(width: 40, height: 5)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .top)
                .allowsHitTesting(false) // dragged by the tray's own gesture, below
        }
        .shadow(color: .black.opacity(0.5), radius: 16, y: -4)
        .contentShape(Rectangle())
        // Controls keep their own gestures; a vertical drag anywhere else moves the tray.
        .gesture(resize(rest: rest))
        .padding(.horizontal, -14) // edge to edge, past the screen's side padding
    }

    private func resize(rest: CGFloat) -> some Gesture {
        // Measured on screen: the tray's own frame moves with the finger as it resizes.
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { drag = $0.translation.height }
            .onEnded { g in
                // Where the tray would come to rest with the swipe's momentum.
                let landing = rest - g.predictedEndTranslation.height
                if landing < half * 0.6 {
                    model.closeTray() // slides away from where the finger left it
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
                        expanded = landing > (half + tall) / 2
                        drag = 0
                    }
                }
            }
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                SpoolLogo()
                    .frame(height: 15)
                Text("SPOOL")
                    .font(Theme.mono(18, weight: .bold))
                    .tracking(4)
            }
            if let statusText {
                Text(statusText)
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
            }
            Spacer()
            LevelMeter(level: model.masterPeak, color: Theme.global)
                .frame(width: 70, height: 6)
        }
    }

    /// Only shown when something needs attention; the iPhone's own indicator covers "mic on".
    private var statusText: String? {
        switch model.audioStatus {
        case .idle: "starting audio…"
        case .running(let input): input ? nil : "no mic"
        case .failed(let msg): "audio error: \(msg)"
        }
    }
}

struct LevelMeter: View {
    let level: Float
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule()
                    .fill(level > 0.95 ? Theme.record : color)
                    .frame(width: geo.size.width * CGFloat(min(1, sqrt(max(0, level)))))
            }
        }
    }
}

/// Page selector docked at the bottom of the screen, in the thumb zone: an icon and a name per
/// page. A tab opens its page in the tray (or folds the tray if that page is up); the shown page's
/// tab is filled with the track colour (white for the global MIX page).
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
        .frame(maxWidth: .infinity)
        .background(Theme.bar.ignoresSafeArea(edges: .bottom))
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
        .foregroundStyle(selected ? Color.black : Theme.dim)
        .background(selected ? accent(page) : Color.clear, in: RoundedRectangle(cornerRadius: 18))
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

    private func accent(_ page: Page) -> Color {
        page.isGlobal ? Theme.global : Theme.tracks[model.selectedTrack]
    }
}

/// The controls of the current page: a plain knob grid, or one box per device.
struct PageControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sections = model.page.sections(mode: model.mode, modSlot: model.modSlot)
        if sections.isEmpty && model.page == .source {
            Text("Plays straight from the tape head.\nShape it on the TAPE page, or switch to CHOP or GRAIN above.")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
        }
        VStack(spacing: 8) {
            ForEach(sections) { section in
                if let title = section.title {
                    // MIX sits on the plain background; FX devices keep their boxes.
                    DeviceBox(title: title, params: section.params, boxed: !model.page.isGlobal)
                } else {
                    KnobGrid(params: section.params)
                }
            }
            if model.page == .master { Mixer() }
        }
        .padding(.top, 4)
    }
}

/// Four columns of knobs; a few controls (`Page.columnSpan`) take two columns.
struct KnobGrid: View {
    let params: [SCParamID]
    private static let columns = 4

    /// Params packed into rows of `columns` cells; a wide control that doesn't fit starts a new row.
    private var rows: [[SCParamID]] {
        var rows: [[SCParamID]] = [[]]
        var used = 0
        for p in params {
            let span = Page.columnSpan(p)
            if used + span > Self.columns { rows.append([]); used = 0 }
            rows[rows.count - 1].append(p)
            used += span
        }
        return rows
    }

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row, id: \.rawValue) { p in
                        ParamControl(param: p)
                            .frame(maxWidth: .infinity)
                            .gridCellColumns(Page.columnSpan(p))
                    }
                    // Pad short rows so every row keeps four equal columns.
                    let free = Self.columns - row.reduce(0) { $0 + Page.columnSpan($1) }
                    ForEach(0..<free, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }
}

/// One device (an effect, the output…) and only the params that affect it. Track params come
/// first in the track colour; params shared by all tracks follow a divider, in white.
struct DeviceBox: View {
    @Environment(AppModel.self) private var model
    let title: String
    let params: [SCParamID]
    var boxed = true

    var body: some View {
        let own = params.filter { !model.spec($0).isGlobal }
        let shared = params.filter { model.spec($0).isGlobal }
        VStack(alignment: .leading, spacing: 6) {
            // An unboxed device (MIX's output) is plain controls, without a title either.
            if boxed {
                Text(title)
                    .font(Theme.mono(10, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(own.isEmpty ? Theme.global : Theme.tracks[model.selectedTrack])
            }
            HStack(alignment: .top, spacing: 4) {
                ForEach(own, id: \.rawValue) { ParamControl(param: $0, size: 50).frame(maxWidth: .infinity) }
                if !own.isEmpty && !shared.isEmpty {
                    Rectangle().fill(Theme.line).frame(width: 1, height: 50)
                }
                ForEach(shared, id: \.rawValue) { ParamControl(param: $0, size: 50).frame(maxWidth: .infinity) }
                // Keep knobs the same width in short boxes as in five-knob ones.
                ForEach(0..<max(0, 5 - params.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(boxed ? Theme.panel : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Explains the knob colours on the FX page: track colour = this track only, white = all tracks.
struct ScopeLegend: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            item(Theme.tracks[model.selectedTrack], "TRACK \(model.selectedTrack + 1) ONLY")
            item(Theme.global, "SHARED BY ALL TRACKS")
            Spacer(minLength: 0)
        }
        .font(Theme.mono(8, weight: .semibold))
        .foregroundStyle(Theme.dim)
    }

    private func item(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
    }
}

/// Play/pause and stop for every track at once.
struct MasterTransport: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let states = model.states
        let anyRunning = states.contains { $0.isRunning }
        HStack(spacing: 8) {
            PadButton(title: anyRunning ? "PAUSE ALL" : "PLAY ALL",
                      systemImage: anyRunning ? "pause.fill" : "play.fill",
                      tint: Theme.global, lit: anyRunning) {
                if anyRunning { model.pauseAll() } else { model.playAll() }
            }
            .disabled(states.allSatisfy(\.isEmpty))
            PadButton(title: "STOP ALL", systemImage: "stop.fill", tint: Theme.global, lit: false) {
                model.stopAll()
            }
            .disabled(states.allSatisfy(\.isEmpty))
        }
    }
}

/// A knob, or a selector for choice params, coloured by whom the param belongs to.
struct ParamControl: View {
    @Environment(AppModel.self) private var model
    let param: SCParamID
    var size: CGFloat = 62

    var body: some View {
        let p = param
        let spec = model.spec(p)
        let value = model.value(p)
        let accent = spec.isGlobal ? Theme.global : Theme.tracks[model.selectedTrack]
        if spec.unit == SC_UNIT_CHOICE {
            ChoiceSelector(
                spec: spec,
                value: value,
                accent: accent,
                label: spec.shortName,
                optionLabel: { model.display(p, Float($0)) },
                groups: Page.isModDestParam(p) ? Page.modDestGroups : nil,
                style: Page.columnSpan(p) > 1 ? .split : .dropdown
            ) { model.set(p, $0) }
        } else {
            let eff = spec.isModulatable ? model.effectiveValue(p) : nil
            Knob(
                spec: spec,
                value: value,
                effective: eff,
                accent: accent,
                label: spec.shortName,
                valueText: model.display(p, value),
                size: size
            ) { model.set(p, $0) }
        }
    }
}

/// Source mode selector, shown on the source page: LOOP · CHOP · GRAIN.
struct ModeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let accent = Theme.tracks[model.selectedTrack]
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
                    .foregroundStyle(selected ? accent : Theme.dim)
                    .background(selected ? Theme.panelHi : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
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
                let value = modValue(st, slot)
                Button {
                    model.modSlot = slot
                } label: {
                    VStack(spacing: 4) {
                        Text("LFO \(slot + 1)")
                            .font(Theme.mono(10, weight: .semibold))
                        BipolarBar(value: value, color: accent)
                            .frame(height: 4)
                        Text(model.modDestName(slot: slot))
                            .font(Theme.mono(8))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity)
                    .background(selected ? Theme.panelHi : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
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
