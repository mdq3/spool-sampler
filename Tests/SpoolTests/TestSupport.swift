import Foundation
import SamplerCore
@testable import Spool

/// Drives an `AppModel` offline, like the real audio graph would: feeds the core mic input,
/// renders it (which applies queued commands and pastes), then pulls the telemetry into the model.
/// The model's audio engine is never started in tests.
@MainActor
extension AppModel {
    /// A model with the click Off, Loop Bars on Free and Sync Off: they default to Rec (a count-in bar before each take),
    /// Auto (takes in whole bars) and Bar (PLAY waits for the downbeat), and tests record and play at once, unless they
    /// set these. Still an untouched new project (`hasUnsavedChanges` false).
    static func offline(projectStore: ProjectStore = .standard) -> AppModel {
        let m = AppModel(projectStore: projectStore)
        m.freeRecording()
        m.markSaved(samples: [])
        return m
    }

    /// Click Off, and every track's Loop Bars on Free and Sync Off (see `offline`).
    func freeRecording() {
        set(SC_G_CLICK, SC_CLICK_OFF)
        for t in 0..<CoreEngine.trackCount {
            set(SC_P_REC_BARS, 0, track: t)
            set(SC_P_LAUNCH, SC_LAUNCH_OFF, track: t)
        }
    }

    /// Sets a choice param to one of its named values (`SC_CLICK_ON`, `SC_FILTER_COMB`…).
    func set<V: RawRepresentable>(_ p: SCParamID, _ v: V, track: Int? = nil) where V.RawValue == UInt32 {
        set(p, Float(v.rawValue), track: track)
    }

    func render(seconds: Double, input: (Int) -> Float = { _ in 0 }) {
        let chunk = 256
        let total = Int(seconds * core.sampleRate)
        var inBuf = [Float](repeating: 0, count: chunk)
        var l = [Float](repeating: 0, count: chunk), r = l
        var done = 0
        while done < total {
            let n = min(chunk, total - done)
            for i in 0..<n { inBuf[i] = input(done + i) }
            sc_process_input(core.handle, inBuf, nil, Int32(n))
            sc_render(core.handle, &l, &r, Int32(n))
            done += n
        }
        tick()
    }

    /// Records `seconds` of a sine into the track and closes the loop (it then plays).
    func recordSine(track: Int, seconds: Double = 0.5, amp: Float = 0.5) {
        command(SC_CMD_RECORD, track: track)
        let sr = core.sampleRate
        render(seconds: seconds) { i in amp * Float(sin(2 * .pi * 440 * Double(i) / sr)) }
        command(SC_CMD_RECORD, track: track)
        render(seconds: 0.02)
    }

    /// Lets queued commands and pastes land.
    func settle() { render(seconds: 0.02) }

    func status(_ track: Int) -> SCTrackStatus { states[track].status }
}

func approxEqual(_ a: Float, _ b: Float, _ tol: Float = 1e-5) -> Bool { abs(a - b) <= tol }
