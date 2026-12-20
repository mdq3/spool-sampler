import PlatformUI
import SamplerCore

/// Single-key commands from a hardware keyboard (on the Mac, `onPlainKey`): the transport, the tracks and the pages.
extension AppModel {
    /// What each key does; false for a key that does nothing here (it goes on to the system).
    func handleKey(_ key: PlainKey) -> Bool {
        let anyRecorded = tracks.contains { !$0.status.isEmpty }
        switch key {
        case .space:
            guard anyRecorded else { return false }
            playPressed()
        case .character("r"):
            guard !selected.status.isFinishing else { return true }
            transport(SC_CMD_RECORD)
        case .character("s"):
            guard anyRecorded else { return false }
            stopAll()
        case .character(let c) where c.isNumber:
            guard let n = c.wholeNumberValue, (1...tracks.count).contains(n) else { return false }
            selectedTrack = n - 1
        case .left, .right:
            let pages = Page.allCases
            let at = pages.firstIndex(of: nav.page) ?? 0
            // The first press opens the tray on the page it shows; then each moves one page along.
            let next = nav.trayOpen ? pages[(at + (key == .right ? 1 : pages.count - 1)) % pages.count] : nav.page
            if !(nav.trayOpen && next == nav.page) { nav.tapPage(next) }
        case .escape:
            guard nav.trayOpen else { return false }
            nav.closeTray()
        default:
            return false
        }
        return true
    }
}
