#if DEBUG
import Foundation
import SamplerCore

/// Layout validation (docs/LAYOUT_TESTING.md): launched with SPOOL_LAYOUT_SCREEN set to a screen's file name from the
/// doc's screen list (`02-tape`, `09-mix-eq`…), the app opens on that screen, so `scripts/layout/capture.sh` can
/// screenshot every screen without tapping. `xcrun simctl launch` passes it on as SIMCTL_CHILD_SPOOL_LAYOUT_SCREEN.
/// Debug builds only.
extension AppModel {
    static var layoutScreen: String? { ProcessInfo.processInfo.environment["SPOOL_LAYOUT_SCREEN"] }

    func showLayoutScreen(_ screen: String) {
        switch screen {
        case "02-tape": nav.tapPage(.tape)
        case "03-mode-loop": setMode(SC_MODE_LOOP); nav.tapPage(.source)
        case "04-mode-slice": setMode(SC_MODE_CHOP); nav.tapPage(.source)
        case "05-mode-grain": setMode(SC_MODE_GRAIN); nav.tapPage(.source)
        case "06-fx": nav.tapPage(.fx)
        case "07-lfo": nav.tapPage(.mod)
        case "08-mix-mixer": nav.mixTab = .mixer; nav.tapPage(.master)
        case "09-mix-eq": nav.mixTab = .eq; nav.tapPage(.master)
        case "10-mix-delay": nav.mixTab = .delay; nav.tapPage(.master)
        case "11-mix-reverb": nav.mixTab = .reverb; nav.tapPage(.master)
        case "12-mix-clock": nav.showClock()
        default: break // 01-home: as launched, the tray closed
        }
    }
}
#endif
