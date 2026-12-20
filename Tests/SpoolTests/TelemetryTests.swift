import Foundation
import Observation
import SamplerCore
import Testing
@testable import Spool

/// A view redraws when something it read changes: these check that the model's telemetry and values tell only the
/// readers of what changed (see TrackTelemetry), so a still or unrelated control isn't redrawn on every tick.
@MainActor
@Suite struct TelemetryObservationTests {
    private final class Flag: @unchecked Sendable { var fired = false }

    /// Whether `act` changes anything that `read` reads.
    private func changes(_ read: () -> Void, after act: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.fired = true }
        act()
        return flag.fired
    }

    @Test func aPlayingTrackMovesOnlyItsOwnLivePieces() {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.5)
        #expect(m.status(0) == SC_TRACK_PLAYING)
        let tick = { m.render(seconds: 0.1) }
        #expect(changes({ _ = m.tracks[0].state }, after: tick)) // the head moved: the waveform redraws
        #expect(changes({ _ = m.tracks[0].scope }, after: tick))
        #expect(!changes({ _ = m.tracks[0].status }, after: tick)) // still playing: transport and pads stay put
        // Another track, empty: nothing it shows moves (its LFOs do run, switched off or not, so its whole `state`
        // and `modValues` change).
        #expect(!changes({ _ = m.tracks[1].status; _ = m.tracks[1].peak; _ = m.tracks[1].scope }, after: tick))
        #expect(!changes({ _ = m.value(SC_P_SPEED, track: 0); _ = m.effectiveValue(SC_P_SPEED, track: 0) },
                         after: tick)) // nothing modulates it
        #expect(changes({ _ = m.tracks[0].status }, after: { m.command(SC_CMD_STOP, track: 0); m.settle() }))
    }

    @Test func anLFOMovesOnlyItsDestinationsValue() {
        let m = AppModel.offline()
        m.recordSine(track: 0, seconds: 0.5)
        #expect(m.modDestName(slot: 0) == "Speed")
        m.set(sc_mod_param(0, SC_MOD_ON), 1)
        m.render(seconds: 0.1)
        let tick = { m.render(seconds: 0.1) }
        #expect(changes({ _ = m.effectiveValue(SC_P_SPEED) }, after: tick))
        #expect(changes({ _ = m.tracks[0].modValues }, after: tick))
        #expect(!changes({ _ = m.effectiveValue(SC_P_FILTER); _ = m.value(SC_P_SPEED) }, after: tick))
    }

    @Test func settingAParamTellsOnlyItsReaders() {
        let m = AppModel.offline()
        #expect(changes({ _ = m.value(SC_P_PAN, track: 2) }, after: { m.set(SC_P_PAN, 0.3, track: 2) }))
        #expect(!changes({ _ = m.value(SC_P_PAN, track: 1); _ = m.value(SC_P_DIST_DRIVE, track: 2) },
                         after: { m.set(SC_P_PAN, -0.3, track: 2) }))
        #expect(!changes({ _ = m.value(SC_P_PAN, track: 2) }, after: { m.set(SC_P_PAN, -0.3, track: 2) })) // the same
        #expect(changes({ _ = m.value(SC_G_TEMPO) }, after: { m.set(SC_G_TEMPO, 100) }))
    }
}
