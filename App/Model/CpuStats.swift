import Observation
import SamplerCore

/// The header's CPU meter (see sc_cpu_load): the render time over the time the buffer lasts, in whole percent so it
/// only redraws when that changes. `peak` holds the worst buffer for a second, then falls back; `worst` and `dropouts`
/// (buffers the system skipped) count since the last `reset`.
@Observable @MainActor
final class CpuStats {
    private(set) var load = 0
    private(set) var peak = 0
    private(set) var worst = 0
    private(set) var dropouts = 0
    @ObservationIgnored private var dropoutBase: Int32 = 0
    @ObservationIgnored private var dropoutTotal: Int32 = 0
    @ObservationIgnored private var peakHeld = 0 // ticks the shown peak still holds

    /// Takes the core's latest reading (each telemetry tick).
    func update(_ l: SCCpuLoad) {
        let newLoad = Int((l.load * 100).rounded()), newPeak = Int((l.peak * 100).rounded())
        if newLoad != load { load = newLoad }
        if newPeak >= peak {
            if newPeak != peak { peak = newPeak }
            peakHeld = 30 // a second at the tick rate
        } else if peakHeld > 0 {
            peakHeld -= 1
        } else {
            let fallen = max(newPeak, peak - 2)
            if fallen != peak { peak = fallen }
        }
        if newPeak > worst { worst = newPeak }
        dropoutTotal = l.dropouts
        let d = Int(dropoutTotal - dropoutBase)
        if d != dropouts { dropouts = d }
    }

    /// Starts the worst buffer and dropout count over.
    func reset() {
        worst = peak
        dropoutBase = dropoutTotal
        dropouts = 0
    }
}
