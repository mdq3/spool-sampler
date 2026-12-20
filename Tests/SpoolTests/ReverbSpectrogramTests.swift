import Foundation
import SamplerCore
import Testing
@testable import Spool

/// The REVERB tab's spectrogram: ridges taken from the reverb's return, spaced so they reach the room's end wall after
/// its 3 s window.
@MainActor
@Suite struct ReverbSpectrogramTests {
    private func tone(_ hz: Double, amp: Float = 0.5) -> [Float] {
        (0..<Int(SC_SCOPE_SAMPLES)).map { amp * Float(sin(2 * .pi * hz * Double($0) / 48_000)) }
    }

    @Test func ridgesAreSpacedOverTheWindowAndDropAtTheWall() {
        let s = ReverbSpectrogram()
        for frame in 0...150 { // 5 s at the model's 30 Hz: past one window
            s.update(tone(1000), sampleRate: 48_000, at: Double(frame) / 30)
        }
        #expect(s.ridges.count >= ReverbSpectrogram.ridgeCount - 1 && s.ridges.count <= ReverbSpectrogram.ridgeCount + 1)
        #expect(s.ridges.allSatisfy { s.depth($0) <= 1 })
        #expect(s.depth(s.ridges[0]) < 0.05) // the newest is at the front
        let interval = ReverbSpectrogram.window / Double(ReverbSpectrogram.ridgeCount) // about 0.136 s
        let gaps = zip(s.ridges, s.ridges.dropFirst()).map { $0.time - $1.time }
        #expect(gaps.allSatisfy { $0 >= interval - 1.0 / 30 && $0 < interval + 1.0 / 30 })
    }

    @Test func aRidgeHoldsTheLoudestFrameSinceTheLast() {
        // A hit between two ridges isn't lost: the next ridge holds its level.
        let s = ReverbSpectrogram()
        s.update(tone(1000, amp: 0), sampleRate: 48_000, at: 0)
        s.update(tone(1000, amp: 0.5), sampleRate: 48_000, at: 0.033) // too soon for a ridge
        #expect(s.ridges.count == 1)
        s.update(tone(1000, amp: 0), sampleRate: 48_000, at: 0.2)
        #expect(s.ridges.count == 2)
        let band = Int(Float(ReverbSpectrogram.bandCount) * log(1000 / 20) / log(1000)) // 1 kHz on the log scale
        #expect(s.ridges[0].levels[band] > -30)
        #expect(s.ridges[1].levels[band] < -80) // the first, silent ridge
    }

    @Test func theReverbTabShowsItsKnobsUnderTheRoom() {
        #expect(MixTab.reverbParams == [SC_G_REVERB_SIZE, SC_G_REVERB_DECAY, SC_G_REVERB_DAMP, SC_G_REVERB_LEVEL,
                                        SC_G_SHIMMER, SC_G_SHIMMER_TONE, SC_G_SHIMMER_INTERVAL, SC_G_SHIMMER_DETUNE])
        let m = AppModel.offline()
        m.nav.trayOpen = true
        m.nav.page = .master
        m.nav.mixTab = .reverb
        #expect(m.nav.reverbShown)
    }
}
