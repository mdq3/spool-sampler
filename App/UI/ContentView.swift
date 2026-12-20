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
            let trayTall = model.nav.trayIsTall
            let trayHeight = model.nav.trayOpen
                ? PageTray.height(rest: trayTall ? tall : half, drag: model.nav.trayDrag)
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
                        .opacity(model.nav.trayOpen && trayTall ? 0 : 1)
                        .modifier(TrayClearance(trayHeight: trayHeight, limit: half, covered: transportHeight + 24))
                    TransportBar()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            transportHeight = $0
                        }
                        // Under the tray: out of reach of taps and VoiceOver.
                        .allowsHitTesting(!model.nav.trayOpen)
                        .accessibilityHidden(model.nav.trayOpen)
                }
                .padding(.bottom, 12) // same as the gap above the transport
                // Tapping off the tray (anywhere on the recorder that isn't a control) folds it.
                .contentShape(Rectangle())
                .onTapGesture { model.nav.closeTray() }

                if model.nav.trayOpen {
                    PageTray(half: half, tall: tall)
                        // A new tray per opening, never a revival of one still sliding away
                        // (a revived tray pops in controls added since instead of sliding them up).
                        .id(model.nav.trayOpenings)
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
        .frame(maxWidth: Self.maxWidth)
        .frame(maxWidth: .infinity)
        .clipped() // the tray slides in from behind the tab bar
        .safeAreaInset(edge: .bottom, spacing: 0) { PageTabs() }
        .background(Theme.background.ignoresSafeArea())
    }

    private static let space = "content"
    /// The widest the layout gets (padding included); a wider window or screen only adds background either side. The
    /// Mac window opens this wide.
    static let maxWidth: CGFloat = 720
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
