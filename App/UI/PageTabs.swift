import SamplerCore
import SwiftUI

/// Page selector docked at the bottom of the screen, in the thumb zone: an icon and a name per
/// page. A tab opens its page in the tray (or folds the tray if that page is up); the shown page's
/// tab is filled like a lit PLAY button (deep sand in light mode, bone in dark mode).
struct PageTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases) { page in
                Button {
                    model.nav.tapPage(page)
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
        .frame(maxWidth: ContentView.maxWidth)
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
                .font(Theme.Fonts.tab)
                .tracking(1)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .foregroundStyle(selected ? Theme.onTransportLit : Theme.dim)
        .background(selected ? Theme.transportLit : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.pill))
        .contentShape(Rectangle())
    }

    /// Highlighted only while the tray is up showing this page.
    private func isShown(_ page: Page) -> Bool { model.nav.trayOpen && model.nav.page == page }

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
