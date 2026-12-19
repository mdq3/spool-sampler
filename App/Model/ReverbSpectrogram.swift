import Foundation
import Observation
import SamplerCore

/// The REVERB tab's spectrogram: the reverb's return (`sc_reverb_scope`) as a row of ridges, each one the spectrum at
/// a moment, newest first. The room draws a ridge further back the older it is, reaching the end wall after `window`
/// seconds whatever the DECAY, at the level it was taken (the reverb's own tail shows as the ridges shrinking).
@Observable @MainActor
final class ReverbSpectrogram {
    struct Ridge {
        /// When it was taken (`now`'s clock).
        let time: TimeInterval
        /// dB in `bandCount` bands, low to high, log spaced over `EQAnalyzer.frequencies`.
        let levels: [Float]
    }

    static let bandCount = 40
    /// How many ridges fill the room's length at most.
    static let ridgeCount = 22
    /// The seconds the room's length shows.
    static let window: TimeInterval = 3

    /// Newest first; none older than `window`.
    private(set) var ridges: [Ridge] = []
    /// The clock the ridges' ages are read against (advanced by each `update`).
    private(set) var now: TimeInterval = 0

    @ObservationIgnored private let analyzer = EQAnalyzer()
    /// The loudest level in each band since the last ridge, so a hit between two isn't missed.
    @ObservationIgnored private var held: [Float] = []
    /// When the next ridge is due: kept on a schedule rather than counted from the last one, so the spacing averages
    /// out to `window / ridgeCount` even where that isn't a whole number of frames.
    @ObservationIgnored private var nextRidge: TimeInterval = -.infinity

    /// One analysis frame (from `AppModel.tick`): holds its levels, and starts a new ridge every `window / ridgeCount`
    /// seconds (to the nearest frame).
    func update(_ samples: [Float], sampleRate: Double, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        let bands = Self.bands(analyzer.levels(samples, sampleRate: Float(sampleRate)))
        held = held.count == bands.count ? zip(held, bands).map(max) : bands
        now = time
        let interval = Self.window / Double(Self.ridgeCount)
        if time >= nextRidge - 0.5 / 30 { // within half a frame of due
            ridges.insert(Ridge(time: time, levels: held), at: 0)
            held = []
            // Behind by more than a ridge (a pause): start the schedule again from now.
            nextRidge = max(nextRidge + interval, time + 0.5 * interval)
        }
        ridges.removeAll { time - $0.time > Self.window }
    }

    /// A ridge's age as a fraction of `window`: 0 just taken, 1 at the end wall.
    func depth(_ ridge: Ridge) -> Float { depth(at: ridge.time) }

    /// How far back something taken at `time` is: 0 at the front, 1 at the end wall.
    func depth(at time: TimeInterval) -> Float {
        Float((now - time) / Self.window)
    }

    /// The analyser's 160 points averaged (in dB) down to `bandCount` bands.
    static func bands(_ levels: [Float]) -> [Float] {
        let per = max(1, levels.count / bandCount)
        return (0..<bandCount).map { b in
            let lo = min(levels.count, b * per), hi = min(levels.count, lo + per)
            guard hi > lo else { return EQAnalyzer.floorDB }
            return levels[lo..<hi].reduce(0, +) / Float(hi - lo)
        }
    }
}
