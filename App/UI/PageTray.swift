import PlatformUI
import SamplerCore
import SwiftUI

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
        let rest = model.nav.trayIsTall ? tall : half
        let height = Self.height(rest: rest, drag: model.nav.trayDrag)
        ZStack(alignment: .top) {
            pageContents(rest: rest)
                // Each page's contents are their own, swapped at once: a page leaving with the
                // default fade would stay put where it last was while the tray moves under it.
                .id(model.nav.page)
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
                .pointerCursor(.upDown)
                .gesture(swipe(rest: rest))
        }
        .contentShape(Rectangle())
        // Controls keep their own gestures; a vertical drag anywhere else swipes the tray. The FX
        // page routes the drag itself (see `pageContents`), so here it is left to the tray's contents.
        .gesture(swipe(rest: rest), including: model.nav.page == .fx ? .subviews : .all)
        .padding(.horizontal, -14) // edge to edge, past the screen's side padding
    }

    private func pageContents(rest: CGFloat) -> some View {
        let page = model.nav.page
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
                // Scrolls when a page is taller than the tray (a sequence's step editor); knobs keep their drags,
                // so it scrolls from the space between and beside them.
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
            .onChanged { model.nav.trayDrag = $0.translation.height }
            .onEnded { g in
                // Where the tray would come to rest with the swipe's momentum.
                let landing = rest - g.predictedEndTranslation.height
                if landing < rest * 0.6 {
                    model.nav.closeTray() // slides away from where the finger left it
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
                        model.nav.trayDrag = 0 // springs back to its height
                    }
                }
            }
    }
}
