import SamplerCore
import Testing
@testable import Spool

/// Tempo clock state in the model: the time signature text, the clock telemetry and the clock tray.
@MainActor
@Suite struct ClockModelTests {
    @Test func meterTextAndTempoFormat() {
        let m = AppModel.offline()
        #expect(m.meterText == "4/4")
        m.set(SC_G_METER, 8)
        #expect(m.meterText == "6/8")
        #expect(m.display(SC_G_METER, 8) == "6/8")
        #expect(m.display(SC_G_TEMPO, 97.4) == "97 BPM")
        #expect(m.display(SC_G_CLICK, 1) == "Rec")
        #expect(m.display(SC_G_CLICK_PITCH, -5) == "-5st")
        #expect(MixTab.clockParams.contains(SC_G_CLICK_PITCH))
    }

    @Test func recordingInBarsShowsTheBar() {
        let m = AppModel.offline()
        #expect(m.recordingBars(m.selected.state) == nil)
        m.set(SC_P_REC_BARS, 5) // 4 bars
        m.command(SC_CMD_RECORD)
        m.render(seconds: 2.5) // into bar 2 at 120 BPM
        #expect(m.recordingBars(m.selected.state) == "BAR 2/4")
        #expect(m.display(SC_P_REC_BARS, 1) == "Auto")
    }

    @Test func clockTelemetryFollowsTheCore() {
        let m = AppModel.offline()
        m.settle()
        #expect(m.clock.running == 0)
        m.set(SC_G_CLICK, SC_CLICK_ON)
        m.render(seconds: 1.25) // 2.5 beats at 120 BPM
        #expect(m.clock.running == 1 && m.clock.clicking == 1)
        #expect(m.clock.bar == 0 && m.clock.beat == 2 && m.clock.beatsPerBar == 4)
    }

    @Test func tempoPadTogglesTheClockTab() {
        let m = AppModel.offline()
        m.nav.showClock() // the MIX tray, on its CLOCK tab
        #expect(m.nav.trayOpen && m.nav.page == .master && m.nav.mixTab == .clock && m.nav.clockShown && m.nav.trayIsTall)
        m.nav.showClock() // already up: folds it
        #expect(!m.nav.trayOpen && !m.nav.clockShown)
        m.nav.tapPage(.master) // MIX reopens where it was
        #expect(m.nav.clockShown)
        m.nav.mixTab = .mixer
        #expect(!m.nav.clockShown)
        m.nav.showClock() // MIX up on another tab: switches to CLOCK rather than folding
        #expect(m.nav.clockShown && m.nav.trayOpenings == 2)
        m.nav.tapPage(.tape)
        m.nav.showClock() // from another page
        #expect(m.nav.clockShown)
        m.resetView()
        #expect(!m.nav.trayOpen && m.nav.mixTab == .mixer)
    }
}
