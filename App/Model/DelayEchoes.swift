import Foundation
import Observation

/// The DELAY tab's echoes: the hits going into the delay, so its pad (`EchoPad`) can send out a ripple as each of
/// their repeats comes back. What goes in is each track's output peak times its delay send (the send taps the track after its
/// level), polled by `AppModel.tick` while the tab is shown; a hit is a rise in it above what the last tick's peak would
/// have decayed to (the core's peak falls with a 0.3 s time constant, `Track.cpp`).
/// The ripples are worked out from the delay's time and feedback as they are now, so moving the puck moves the
/// echoes still on their way.
@Observable @MainActor
final class DelayEchoes {
    struct Hit: Equatable {
        /// When it went in (`now`'s clock).
        let time: TimeInterval
        /// Its peak, linear.
        let level: Float
    }

    /// A repeat's ripple, out now: the k-th of a hit (1: the first echo), `age` seconds after it came back (before it
    /// with REVERSE, whose ripple closes in on it: negative), how loud it is (`strength`, 0…1 between `floorDB` and
    /// 0 dBFS: how bright), and how far it has fallen from its hit's first repeat (`reach`, 1 for the first and all of
    /// them at 100% feedback, down to 0 at `reachRangeDB` below it: how far the ripple goes, so it shows the feedback
    /// whatever the level going in).
    struct Ring: Equatable {
        let repeatIndex: Int
        let age: TimeInterval
        let strength: Float
        let reach: Float
    }

    /// The quietest repeat that still gets a ripple: low, as what goes in is often well below full scale and its
    /// repeats are heard long after they've fallen 48 dB.
    static let floorDB: Float = -72
    /// The quietest hit counted: higher, so noise going in doesn't start ripples.
    static let hitFloorDB: Float = -48
    static var hitFloor: Float { pow(10, hitFloorDB / 20) }
    /// How far a repeat falls from its hit's first before its ripple is at its shortest (a quarter of the pad): over
    /// this range the ripples shrink with the feedback.
    static let reachRangeDB: Float = 48
    static var floor: Float { pow(10, floorDB / 20) }
    /// How much a tick's level must rise above the last one's decayed level to count as a new hit.
    static let rise: Float = 1.3
    /// The core's peak hold time constant.
    static let peakFall: TimeInterval = 0.3
    /// How long a repeat's ripple takes to spread out and fade (whatever the delay time: at short times they overlap).
    static let ripple: TimeInterval = 1.6
    /// A rise this soon after a hit is the same sound still building (a hit's peak climbs over a few ticks): it raises
    /// that hit's level rather than starting a hit of its own.
    static let mergeWindow: TimeInterval = 0.15
    /// …and a rise within this share of a delay time after a hit too, so chains start at most about once a delay
    /// time: a busy loop's every hit would otherwise start a chain of its own, landing between the others' repeats and
    /// hiding the delay's rhythm.
    static let mergeShare: Double = 0.9

    /// How soon after a hit a rise still folds into it.
    static func merge(seconds: Double) -> TimeInterval { max(mergeWindow, mergeShare * seconds) }
    /// Ripples going out this close together on the same side (several hits' repeats landing at once, as at high
    /// feedback) are drawn as one, the strongest. A left and a right one are both kept: both sound.
    static let togetherWindow: TimeInterval = 0.08
    /// The most ripples out at once, the newest kept: very short times with high feedback would send dozens.
    static let maxRings = 16
    static let maxHits = 24

    /// Newest first; none whose last repeat has died away.
    private(set) var hits: [Hit] = []

    @ObservationIgnored private var lastLevel: Float = 0
    @ObservationIgnored private var lastTime: TimeInterval = -.infinity

    /// How long after a hit its last ring goes out: its loudest possible repeats down to `floorDB`.
    static func tail(seconds: Double, feedback: Float) -> TimeInterval {
        let fb = min(max(feedback, 0), 0.999)
        // The first repeat comes back at the hit's level, each after it `feedback` times the last.
        let repeats = fb > 0.001 ? 1 + Double(log(floor) / log(fb)).rounded(.up) : 1
        return seconds * min(max(1, repeats), 5000) + ripple // 100%: as good as never
    }

    /// One tick: the level going into the delay now. Adds a hit where it rose, and drops the hits that have died away.
    func update(level: Float, at time: TimeInterval, seconds: Double, feedback: Float) {
        let expected = lastLevel * Float(exp(-(time - lastTime) / Self.peakFall))
        var next = hits
        if level >= Self.hitFloor && level > expected * Self.rise {
            if let newest = next.first, time - newest.time < Self.merge(seconds: seconds) {
                next[0] = Hit(time: newest.time, level: max(newest.level, level)) // still the same sound
            } else {
                next.insert(Hit(time: time, level: level), at: 0)
            }
        }
        lastLevel = level
        lastTime = time
        let tail = Self.tail(seconds: seconds, feedback: feedback)
        next = Array(next.prefix(while: { time - $0.time <= tail }).prefix(Self.maxHits))
        if next != hits { hits = next }
    }

    /// The ripples out at `now`, newest first (with REVERSE, the nearest to arriving first): those going out within
    /// `togetherWindow` of each other drawn as one, at most `maxRings`. Once a newer hit's first repeat has gone out an
    /// older hit sends no more (those already out finish), so the ripples go out a delay time apart: the newest
    /// chain's rhythm, not several chains' interleaved.
    static func rings(_ hits: [Hit], now: TimeInterval, seconds: Double, feedback: Float, reverse: Bool) -> [Ring] {
        guard seconds > 0 else { return [] }
        let life = ripple
        var rings: [Ring] = []
        collect: for (i, hit) in hits.enumerated() {
            // When the next newer hit's first repeat sounds: this hit's repeats from then on aren't drawn.
            let cutoff = i == 0 ? TimeInterval.infinity : hits[i - 1].time + seconds
            // Only the repeats whose window is around now: from the one due `life` ago to the one due `life` ahead.
            let first = max(1, Int(((now - hit.time - life) / seconds).rounded(.down)))
            let last = Int(((now - hit.time + life) / seconds).rounded(.up))
            guard last >= first else { continue }
            for k in first...min(last, first + 2000) {
                let level = hit.level * pow(feedback, Float(k - 1)) // the first at the hit's level
                guard level >= floor else { break }
                guard hit.time + Double(k) * seconds < cutoff else { break }
                let age = now - (hit.time + Double(k) * seconds)
                let lit = reverse ? (age > -life && age <= 0) : (age >= 0 && age < life)
                guard lit else { continue }
                let db = 20 * log10(min(1, level))
                let fall = k == 1 ? 0 : 20 * log10(max(1e-9, pow(feedback, Float(k - 1)))) // dB, ≤ 0
                rings.append(Ring(repeatIndex: k, age: age, strength: min(1, max(0, 1 - db / floorDB)),
                                  reach: min(1, max(0, 1 + fall / reachRangeDB))))
                if rings.count >= 400 { break collect }
            }
        }
        // Nearest their moment first, then each one too close to one kept before it on the same side (odd repeats
        // left, even right) folded into it.
        rings.sort { abs($0.age) < abs($1.age) }
        var kept: [Ring] = []
        for ring in rings {
            if let i = kept.firstIndex(where: {
                abs($0.age - ring.age) < togetherWindow && $0.repeatIndex % 2 == ring.repeatIndex % 2
            }) {
                let k = kept[i]
                let strongest = ring.strength > k.strength ? ring : k
                kept[i] = Ring(repeatIndex: strongest.repeatIndex, age: k.age, strength: max(k.strength, ring.strength),
                               reach: max(k.reach, ring.reach))
            } else if kept.count < maxRings {
                kept.append(ring)
            }
        }
        return kept
    }
}
