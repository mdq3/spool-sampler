import SamplerCore
import Testing
@testable import Spool

/// Tempo clock state in the model: the time signature text, the clock telemetry and the CLOCK tab.
@MainActor
@Suite struct ClockModelTests {
    @Test func meterTextAndTempoFormat() {
        let m = AppModel()
        #expect(m.meterText == "4/4")
        m.set(SC_G_METER, 8)
        #expect(m.meterText == "6/8")
        #expect(m.display(SC_G_METER, 8) == "6/8")
        #expect(m.display(SC_G_TEMPO, 97.4) == "97 BPM")
        #expect(m.display(SC_G_CLICK, 1) == "Rec")
    }

    @Test func recordingInBarsShowsTheBar() {
        let m = AppModel()
        #expect(m.recordingBars(m.selectedState) == nil)
        m.set(SC_G_REC_BARS, 5) // 4 bars
        m.command(SC_CMD_RECORD)
        m.render(seconds: 2.5) // into bar 2 at 120 BPM
        #expect(m.recordingBars(m.selectedState) == "BAR 2/4")
        #expect(m.display(SC_G_REC_BARS, 1) == "Auto")
    }

    @Test func clockTelemetryFollowsTheCore() {
        let m = AppModel()
        m.settle()
        #expect(m.clock.running == 0)
        m.set(SC_G_CLICK, 2)
        m.render(seconds: 1.25) // 2.5 beats at 120 BPM
        #expect(m.clock.running == 1 && m.clock.clicking == 1)
        #expect(m.clock.bar == 0 && m.clock.beat == 2 && m.clock.beatsPerBar == 4)
    }

    @Test func tempoPadOpensTheClockTab() {
        let m = AppModel()
        m.showClock()
        #expect(m.trayOpen && m.page == .master && m.mixTab == .clock)
        m.showClock() // already up: stays open
        #expect(m.trayOpen)
        m.resetView()
        #expect(m.mixTab == .mixer)
    }
}
