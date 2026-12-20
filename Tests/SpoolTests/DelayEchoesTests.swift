import Foundation
import SamplerCore
import Testing
@testable import Spool

/// The DELAY tab's echoes: hits found in the level going into the delay, and the rings their repeats light, one delay
/// time apart.
@MainActor
@Suite struct DelayEchoesTests {
    /// The core's peak as polled at 30 Hz: `hits` jump it up, and it falls with its 0.3 s time constant between.
    private func feed(_ e: DelayEchoes, hits: [Double: Float], until end: Double, seconds: Double = 0.5,
                      feedback: Float = 0.5) {
        var level: Float = 0
        for frame in 0...Int(end * 30) {
            let t = Double(frame) / 30
            level *= Float(exp(-(1.0 / 30) / DelayEchoes.peakFall))
            if let h = hits.first(where: { abs($0.key - t) < 1.0 / 60 })?.value { level = max(level, h) }
            e.update(level: level, at: t, seconds: seconds, feedback: feedback)
        }
    }

    @Test func aRiseIsAHitButTheDecayIsNot() {
        let e = DelayEchoes()
        feed(e, hits: [0.2: 0.5], until: 1)
        #expect(e.hits.count == 1)
        #expect(abs(e.hits[0].time - 0.2) < 0.02 && e.hits[0].level == 0.5)
        feed(e, hits: [1.2: 0.5], until: 1.5) // a second hit while the first still echoes
        #expect(e.hits.count == 2)
    }

    @Test func fullFeedbackKeepsEveryRepeatAsLoudAsTheFirst() {
        // What makes each ripple reach as far as the first at 100%.
        let hits = [DelayEchoes.Hit(time: 0, level: 0.5)]
        let first = DelayEchoes.rings(hits, now: 0.52, seconds: 0.5, feedback: 1, reverse: false)
        let tenth = DelayEchoes.rings(hits, now: 5.02, seconds: 0.5, feedback: 1, reverse: false)
        #expect(first.map(\.repeatIndex) == [1] && tenth.first?.repeatIndex == 10)
        #expect(first[0].strength == tenth.first?.strength)
        #expect(first[0].reach == 1 && tenth.first?.reach == 1)
        // At 50% each falls 6 dB, an eighth of the 48 dB range, short of the last, whatever the hit's level.
        let quiet = [DelayEchoes.Hit(time: 0, level: 0.01)]
        let second = DelayEchoes.rings(quiet, now: 1.02, seconds: 0.5, feedback: 0.5, reverse: false)
        #expect(second.last?.reach == 1 && abs((second.first?.reach ?? 0) - (1 - 6.02 / 48)) < 0.01)
    }

    @Test func aSoundThatBuildsOverAFewTicksIsOneHit() {
        // A peak that climbs over three ticks (as a hit's often does) is one hit, at its start, at its top level.
        let e = DelayEchoes()
        for (i, level) in [Float(0.1), 0.2, 0.4].enumerated() {
            e.update(level: level, at: Double(i) / 30, seconds: 0.5, feedback: 0.5)
        }
        #expect(e.hits == [DelayEchoes.Hit(time: 0, level: 0.4)])
        // A rise within most of a delay time still folds into it; once that has passed, it's a hit of its own.
        e.update(level: 0.9, at: 0.3, seconds: 0.5, feedback: 0.5)
        #expect(e.hits == [DelayEchoes.Hit(time: 0, level: 0.9)])
        e.update(level: 0.1, at: 0.4, seconds: 0.5, feedback: 0.5)
        e.update(level: 0.95, at: 0.5, seconds: 0.5, feedback: 0.5)
        #expect(e.hits.count == 2)
    }

    @Test func aBusyLoopsRipplesGoOutADelayTimeApart() {
        // A hit every eighth at 1/4 (0.5 s): chains start once a delay time, and each newer one takes over from the
        // last, so a ripple goes out every 0.5 s, not every 0.25 s.
        let e = DelayEchoes()
        var hits: [Double: Float] = [:]
        for i in 0..<16 { hits[Double(i) * 0.25] = 0.5 }
        feed(e, hits: hits, until: 4, seconds: 0.5, feedback: 0.8)
        let starts = e.hits.map(\.time).sorted()
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= 0.45 })
        // Sample ripples going out (age just past 0) every 30th of a second over two seconds.
        var launches: [Double] = []
        for frame in 0..<60 {
            let now = 2 + Double(frame) / 30
            let fresh = DelayEchoes.rings(e.hits, now: now, seconds: 0.5, feedback: 0.8, reverse: false)
                .filter { $0.age >= 0 && $0.age < 1.0 / 30 }
            // One ripple can read as fresh on two neighbouring frames: count it once.
            if !fresh.isEmpty && now - (launches.last ?? -1) > 0.05 { launches.append(now) }
        }
        #expect(zip(launches, launches.dropFirst()).allSatisfy { $1 - $0 > 0.4 })
        #expect(launches.count == 4)
    }

    @Test func ripplesGoingOutTogetherAreDrawnAsOne() {
        // Two hits 30 ms apart (two parts of one sound the merge missed, or repeats landing together): one ripple each
        // repeat, the louder's.
        let hits = [DelayEchoes.Hit(time: 0.03, level: 0.2), DelayEchoes.Hit(time: 0, level: 0.5)]
        let rings = DelayEchoes.rings(hits, now: 0.55, seconds: 0.5, feedback: 0.5, reverse: false)
        #expect(rings.count == 1)
        #expect(rings[0].strength == DelayEchoes.rings([hits[1]], now: 0.55, seconds: 0.5, feedback: 0.5, reverse: false)[0].strength)
        // Never more than `maxRings`, even at 10 ms and full feedback.
        let fast = DelayEchoes.rings([DelayEchoes.Hit(time: 0, level: 1)], now: 3, seconds: 0.01, feedback: 1, reverse: false)
        #expect(fast.count <= DelayEchoes.maxRings)
    }

    @Test func aLeftAndARightRippleTogetherAreBothDrawn() {
        // One hit's second repeat (right) lands with a later hit's first (left): both sound, so both are drawn.
        let hits = [DelayEchoes.Hit(time: 0.52, level: 0.3), DelayEchoes.Hit(time: 0, level: 0.5)]
        let rings = DelayEchoes.rings(hits, now: 1.03, seconds: 0.5, feedback: 0.5, reverse: false)
        let together = rings.filter { $0.age < DelayEchoes.togetherWindow }
        #expect(Set(together.map { $0.repeatIndex % 2 }) == [0, 1])
    }

    @Test func aQuietHitAtHighFeedbackRipplesAsLongAsItIsHeard() {
        // -40 dB going in at 90% feedback: about 35 repeats before -72 dB, so the 30th (15 s on) still ripples.
        let hits = [DelayEchoes.Hit(time: 0, level: 0.01)]
        #expect(DelayEchoes.rings(hits, now: 15.02, seconds: 0.5, feedback: 0.9, reverse: false).first?.repeatIndex == 30)
        let e = DelayEchoes()
        e.update(level: 0.01, at: 0, seconds: 0.5, feedback: 0.9)
        e.update(level: 0, at: 15, seconds: 0.5, feedback: 0.9)
        #expect(e.hits.count == 1) // not dropped while its repeats still sound
    }

    @Test func silenceAndQuietInputAreNoHits() {
        let e = DelayEchoes()
        feed(e, hits: [0.1: DelayEchoes.hitFloor * 0.5], until: 1)
        #expect(e.hits.isEmpty)
    }

    @Test func eachRepeatRingsOneDelayTimeAfterTheLast() {
        let hits = [DelayEchoes.Hit(time: 10, level: 1)]
        func rings(at t: Double, reverse: Bool = false) -> [DelayEchoes.Ring] {
            DelayEchoes.rings(hits, now: t, seconds: 0.5, feedback: 0.5, reverse: reverse)
        }
        // Each repeat's ripple goes out as it comes back and lasts `ripple` (1.6 s), so the last few are still out.
        #expect(rings(at: 10.3).isEmpty) // before the first echo
        #expect(rings(at: 10.52).map(\.repeatIndex) == [1])
        #expect(rings(at: 11.02).map(\.repeatIndex) == [2, 1]) // the one just out first
        #expect(rings(at: 11.52).map(\.repeatIndex) == [3, 2, 1])
        #expect(abs(rings(at: 11.52)[0].age - 0.02) < 1e-9)
        // Each quieter than the last at 50% feedback.
        #expect(rings(at: 11.02)[1].strength > rings(at: 11.02)[0].strength)
        // Reversed, a repeat's ripple closes in before its moment instead, and is gone once it comes.
        #expect(rings(at: 10.45, reverse: true).map(\.repeatIndex) == [1, 2, 3, 4])
        #expect(rings(at: 10.55, reverse: true).map(\.repeatIndex) == [2, 3, 4])
    }

    @Test func repeatsBelowTheFloorDontRingAndHitsDropAfterTheirTail() {
        let hits = [DelayEchoes.Hit(time: 0, level: 0.5)]
        // At 10% feedback the fifth repeat is at -86 dB: under the -72 dB floor (the fourth, at -66 dB, isn't). Its
        // ripple goes out at 2 s and is gone by 3.6 s; the fifth's never comes.
        #expect(DelayEchoes.rings(hits, now: 1.52, seconds: 0.5, feedback: 0.1, reverse: false).map(\.repeatIndex) == [3, 2, 1])
        #expect(DelayEchoes.rings(hits, now: 3.2, seconds: 0.5, feedback: 0.1, reverse: false).map(\.repeatIndex) == [4])
        #expect(DelayEchoes.rings(hits, now: 3.7, seconds: 0.5, feedback: 0.1, reverse: false).isEmpty)
        let e = DelayEchoes()
        feed(e, hits: [0: 0.5], until: 0.5, seconds: 0.5, feedback: 0.1)
        #expect(e.hits.count == 1)
        let tail = DelayEchoes.tail(seconds: 0.5, feedback: 0.1)
        #expect(abs(tail - 4.1) < 1e-9) // 5 repeats down to the floor, then the last one's ripple
        e.update(level: 0, at: 100, seconds: 0.5, feedback: 0.1)
        #expect(e.hits.isEmpty)
    }

    @Test func noFeedbackStillRingsTheFirstRepeatOnly() {
        let hits = [DelayEchoes.Hit(time: 0, level: 0.5)]
        #expect(DelayEchoes.rings(hits, now: 0.52, seconds: 0.5, feedback: 0, reverse: false).isEmpty == false)
        #expect(DelayEchoes.rings(hits, now: 2.2, seconds: 0.5, feedback: 0, reverse: false).isEmpty)
    }

    @Test func delaySecondsFollowsSyncAndTempo() {
        let m = AppModel.offline()
        m.set(SC_G_DELAY_SYNC, 0)
        m.set(SC_G_DELAY_TIME, 250)
        #expect(abs(m.delaySeconds - 0.25) < 1e-6)
        m.set(SC_G_DELAY_SYNC, 1) // the default note, 1/8D, at 120
        #expect(abs(m.delaySeconds - 0.375) < 1e-6)
    }
}
