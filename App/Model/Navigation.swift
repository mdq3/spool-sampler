import Observation
import SamplerCore
import SwiftUI

/// Why the projects sheet was opened: to browse (the header's button, File > Projects…), or straight into one of its
/// prompts (the File menu's New Project with unsaved changes, Save As New…, or a save that failed).
enum ProjectsRequest: Equatable {
    case browse
    case newProject
    case saveAsNew
    /// A project just brought in from outside the app (Files, AirDrop), to load: asked about first if work would be lost.
    case open(ProjectInfo)
    case failed(String)
}

/// Where the user is: the page tray (open or not, on which page, its drag) and what each page has picked (LFO slot,
/// effect, MIX tab, EQ node). The selected track is the model's (`AppModel.selectedTrack`): it is what the pages edit.
@Observable @MainActor
final class Navigation {
    var page: Page = .tape
    /// Whether the page tray (the selected page's controls) is pulled up over the bottom of the screen.
    var trayOpen = false
    /// Counts tray openings, so each opening can be a fresh tray view.
    private(set) var trayOpenings = 0
    /// The tray's drag in progress (points, positive = down). Kept here rather than in the tray: a
    /// tray dismissed by a swipe can be revived mid-transition when reopened, still carrying the
    /// old offset. Reset as the tray opens, in the same animation, so the recorder's room for the
    /// tray follows the tray exactly.
    var trayDrag: CGFloat = 0
    var modSlot = 0
    /// The effect picked on the FX page, if any yet (`AppModel.fxSlot` falls back to the top of the chain).
    var fxPicked: SCInsert?
    var mixTab: MixTab = .mixer
    /// The EQ node picked on its graph.
    var eqBand: EQBand = .band2
    /// The projects sheet is up, and what it was opened for (the header's button, or a menu command).
    var projects: ProjectsRequest?

    /// Whether the tray stands tall (up to just under the track pads) rather than half the screen.
    var trayIsTall: Bool { page.tallTray }
    /// Whether the clock settings are up: the MIX tray on its CLOCK tab.
    var clockShown: Bool { trayOpen && page == .master && mixTab == .clock }
    /// Whether the EQ panel is on screen (so the analysis runs).
    var eqShown: Bool { trayOpen && page == .master && mixTab == .eq }
    /// Whether the mixer's strips are on screen (so their EQ previews' analysis runs).
    var mixerShown: Bool { trayOpen && page == .master && mixTab == .mixer }

    /// A page tab was pressed: opens the tray on that page, or folds it if that page is already up.
    func tapPage(_ p: Page) {
        withAnimation(Self.trayAnimation) {
            if trayOpen && page == p {
                trayOpen = false
            } else {
                page = p
                openTray()
            }
        }
    }

    /// The tempo pad was pressed: opens the MIX tray on its CLOCK tab, or folds the tray if that is already up.
    func showClock() {
        withAnimation(Self.trayAnimation) {
            if clockShown {
                trayOpen = false
            } else {
                page = .master
                mixTab = .clock
                openTray()
            }
        }
    }

    func closeTray() {
        guard trayOpen else { return }
        withAnimation(Self.trayAnimation) { trayOpen = false }
    }

    /// As at launch: the tray closed on its first page, LFO 1, the top effect, the mixer.
    func reset() {
        closeTray()
        page = .tape
        modSlot = 0
        fxPicked = nil
        mixTab = .mixer
    }

    private func openTray() {
        if !trayOpen {
            trayOpenings += 1
            trayDrag = 0
        }
        trayOpen = true
    }

    private static let trayAnimation = Animation.spring(response: 0.32, dampingFraction: 0.9)
}
