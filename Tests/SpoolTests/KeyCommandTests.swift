import PlatformUI
import SamplerCore
import Testing
@testable import Spool

/// Single-key commands from a hardware keyboard (`AppModel.handleKey`).
@MainActor
@Suite struct KeyCommandTests {
    @Test func spacePlaysAndPausesOnceSomethingIsRecorded() {
        let m = AppModel.offline()
        #expect(!m.handleKey(.space)) // nothing to play: the key is left to the system
        m.recordSine(track: 0, seconds: 0.3)
        #expect(m.status(0) == SC_TRACK_PLAYING)
        #expect(m.handleKey(.space))
        m.settle()
        #expect(m.status(0) == SC_TRACK_STOPPED && m.states[0].paused == 1)
        #expect(m.handleKey(.space))
        m.settle()
        #expect(m.status(0) == SC_TRACK_PLAYING)
    }

    @Test func rRecordsTheSelectedTrackAndSStops() {
        let m = AppModel.offline()
        m.selectedTrack = 1
        #expect(m.handleKey(.character("r")))
        m.render(seconds: 0.2) { _ in 0.3 }
        #expect(m.status(1) == SC_TRACK_RECORDING)
        #expect(m.handleKey(.character("r")))
        m.settle()
        #expect(m.status(1) == SC_TRACK_PLAYING)
        #expect(m.handleKey(.character("s")))
        m.settle()
        #expect(m.status(1) == SC_TRACK_STOPPED)
    }

    @Test func numbersSelectTracks() {
        let m = AppModel.offline()
        #expect(m.handleKey(.character("3")))
        #expect(m.selectedTrack == 2)
        #expect(!m.handleKey(.character("9"))) // no such track
        #expect(m.selectedTrack == 2)
    }

    @Test func arrowsOpenTheTrayThenStepThroughThePages() {
        let m = AppModel.offline()
        #expect(!m.nav.trayOpen)
        #expect(m.handleKey(.right))
        #expect(m.nav.trayOpen && m.nav.page == .tape) // opens on the page it shows
        #expect(m.handleKey(.right))
        #expect(m.nav.page == .source)
        #expect(m.handleKey(.left))
        #expect(m.handleKey(.left))
        #expect(m.nav.page == Page.allCases.last) // wraps around
        #expect(m.handleKey(.escape))
        #expect(!m.nav.trayOpen)
        #expect(!m.handleKey(.escape)) // nothing to close
    }

    @Test func otherKeysAreLeftAlone() {
        let m = AppModel.offline()
        #expect(!m.handleKey(.character("q")))
        #expect(!m.handleKey(.up))
    }
}
