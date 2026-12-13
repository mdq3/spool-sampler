import Foundation
import SamplerCore
import Testing

/// Loop mode's own params: wow/flutter, hiss, the second head and bounce.
@Suite struct LoopModeTests {
    /// Records `seconds` of `input(i)` (i counts from the start of the recording).
    func record(_ h: Harness, seconds: Double, _ input: @escaping (Int) -> Float) {
        h.command(SC_CMD_RECORD)
        let start = h.frame
        h.run(seconds: seconds) { input($0 - start) }
        h.command(SC_CMD_RECORD)
    }

    /// Lengths (in samples, fractional) of the sine's cycles, from rising zero crossings.
    func cycleLengths(_ x: [Float]) -> [Double] {
        var crossings: [Double] = []
        for i in 1..<x.count where x[i - 1] < 0 && x[i] >= 0 {
            crossings.append(Double(i - 1) + Double(-x[i - 1] / (x[i] - x[i - 1])))
        }
        return zip(crossings.dropFirst(), crossings).map { $0 - $1 }
    }

    /// Range of the middle 90% (ignores the few odd cycles at the recording's seam).
    func spread(_ x: [Double]) -> Double {
        let s = x.sorted()
        guard s.count > 20 else { return 0 }
        return s[s.count * 95 / 100] - s[s.count * 5 / 100]
    }

    /// Indices where |x| > threshold, grouped into separate events.
    func events(_ x: [Float], threshold: Float = 0.1) -> [Int] {
        var out: [Int] = []
        for i in x.indices where abs(x[i]) > threshold {
            if let last = out.last, i - last < 100 { continue }
            out.append(i)
        }
        return out
    }


    @Test func wowAndFlutterBendPitchButNotTheTapeClock() {
        func render(wow: Float, flutter: Float) -> (spread: Double, playhead: Float) {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.set(SC_P_WOW, wow)
            h.set(SC_P_FLUTTER, flutter)
            h.run(seconds: 0.1)
            let out = h.run(seconds: 1.8)
            return (spread(cycleLengths(Array(out.l))), h.state().playhead)
        }
        let dry = render(wow: 0, flutter: 0)
        let wow = render(wow: 1, flutter: 0)
        let flutter = render(wow: 0, flutter: 1)
        #expect(dry.spread < 0.1)
        #expect(wow.spread > 8)   // ±7% of a 109-sample cycle
        #expect(flutter.spread > 2)
        // The read point moves, the tape head doesn't: synced LFOs and slices keep time.
        #expect(abs(wow.playhead - dry.playhead) < 1e-5)
        #expect(abs(flutter.playhead - dry.playhead) < 1e-5)
    }

    @Test func hissAddsHissAndDullsHighs() {
        func render(hiss: Float, freq: Double) -> [Float] {
            let h = Harness()
            h.dryOnly()
            record(h, seconds: 1.0) { freq == 0 ? 0 : 0.5 * Float(sin(2 * .pi * freq * Double($0) / 48_000)) }
            h.set(SC_P_HISS, hiss)
            h.run(seconds: 0.1)
            return h.run(seconds: 0.5).l
        }
        let fresh = render(hiss: 0, freq: 8000), worn = render(hiss: 1, freq: 8000)
        #expect(power(worn, 8000, 48_000) < 0.05 * power(fresh, 8000, 48_000))
        #expect(rms(render(hiss: 0, freq: 0)) == 0)
        #expect(rms(render(hiss: 1, freq: 0)) > 0.002)
    }

    @Test func secondHeadEchoesAFractionOfTheLoopLater() {
        let h = Harness()
        h.dryOnly()
        record(h, seconds: 1.0) { $0 == 24_000 ? 0.8 : 0 }
        h.set(SC_P_HEAD2_OFFSET, 0.25)
        h.set(SC_P_HEAD2_LEVEL, 1)
        h.run(seconds: 0.01)
        #expect(h.state().head2Playhead < 0) // off by default
        h.set(SC_P_HEAD2, 1)
        let out = h.run(seconds: 1.0).l
        // The marker trails the tape head by OFFSET of the loop.
        let st = h.state()
        #expect(abs(Double(fract(st.playhead - st.head2Playhead)) - 0.25) < 0.01)
        let hits = events(out)
        let len = Double(h.state().lengthSeconds) * 48_000
        #expect(hits.count == 2)
        if hits.count == 2 {
            #expect(abs(Double(hits[1] - hits[0]) - 0.25 * len) < 4)
        }
        // Switched off there is only the main head.
        h.set(SC_P_HEAD2, 0)
        h.run(seconds: 0.01)
        let dry = h.run(seconds: 1.0).l
        #expect(events(dry).count == 1)
        #expect(h.state().head2Playhead < 0)
    }

    func fract(_ x: Float) -> Float { x - x.rounded(.down) }

    @Test func bounceTurnsAroundAtTheEdges() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_BOUNCE, 1)
        h.run(seconds: 0.9)
        for _ in 0..<10 { // around the end edge: no wrap back to the start
            h.run(seconds: 0.02)
            #expect(h.state().playhead > 0.85)
        }
        h.run(seconds: 0.2)
        let a = h.state().playhead
        h.run(seconds: 0.1)
        #expect(h.state().playhead < a) // running backwards
        // Switched off while running backwards: it turns forward once more at the start edge.
        h.set(SC_P_BOUNCE, 0)
        h.run(seconds: 0.7)
        let b = h.state().playhead
        h.run(seconds: 0.1)
        #expect(h.state().playhead > b)
        h.run(seconds: 1.0)
        #expect(h.state().playhead > b) // and keeps wrapping forward
    }

    @Test func secondHeadFollowsTheBouncingPath() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        let len = Double(h.state().lengthSeconds)
        h.set(SC_P_BOUNCE, 1)
        h.set(SC_P_HEAD2, 1)
        h.set(SC_P_HEAD2_OFFSET, 0.1)
        func heads() -> (h1: Float, h2: Float) { (h.state().playhead, h.state().head2Playhead) }
        h.run(seconds: 0.5 * len)
        var p = heads()
        #expect(abs(p.h1 - p.h2 - 0.1) < 0.01) // forward: head 2 to the left
        h.run(seconds: 0.52 * len)              // head 1 turned at the end, 0.02 ago
        p = heads()
        #expect(p.h1 > 0.95 && p.h2 < p.h1)   // head 2 still runs into the edge...
        #expect(abs(p.h2 - 0.92) < 0.01)
        h.run(seconds: 0.15 * len)
        p = heads()
        #expect(abs(p.h2 - p.h1 - 0.1) < 0.01) // ...then follows head 1 back, to its right
        // Stopping while running backwards: head 2 stays on the right.
        h.command(SC_CMD_PLAY)
        for _ in 0..<20 {
            h.run(seconds: 0.03)
            p = heads()
            #expect(abs(p.h2 - p.h1 - 0.1) < 0.01)
        }
    }

    @Test func secondHeadStaysBehindWhenReverseTapeStops() {
        let h = Harness()
        h.dryOnly()
        h.recordSine(seconds: 1.0)
        h.set(SC_P_SPEED, -1)
        h.set(SC_P_HEAD2, 1)
        h.set(SC_P_HEAD2_OFFSET, 0.1)
        h.run(seconds: 0.3)
        h.command(SC_CMD_PLAY)
        for _ in 0..<20 {
            h.run(seconds: 0.03)
            let st = h.state()
            #expect(abs(Double(fract(st.head2Playhead - st.playhead)) - 0.1) < 0.01)
        }
    }

    /// Head 2's own output while a caliper is dragged (UI-style steps) or swept by an LFO: it keeps
    /// the tape's pitch instead of bending with every move of the window.
    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func secondHeadKeepsPitchWhileCalipersMove(bounce: Bool, lfo: Bool) {
        func render(head2: Bool) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 4.0)
            h.set(SC_P_BOUNCE, bounce ? 1 : 0)
            h.set(SC_P_HEAD2, head2 ? 1 : 0)
            h.set(SC_P_HEAD2_LEVEL, 1)
            h.set(SC_P_HEAD2_OFFSET, 0.3)
            h.run(seconds: 0.2)
            var out: [Float] = []
            if lfo {
                h.set(sc_mod_param(0, SC_MOD_DEST), destIndex(of: SC_P_END))
                h.set(sc_mod_param(0, SC_MOD_DEPTH), 0.5)
                h.set(sc_mod_param(0, SC_MOD_SYNC), 0)
                h.set(sc_mod_param(0, SC_MOD_RATE), 0.6)
                out = h.run(seconds: 3.0).l
            } else {
                // Drag END from 100% to 50% and back over 3 s, one step per 60 Hz touch event.
                for k in 0..<180 {
                    let x = Float(k) / 90
                    h.set(SC_P_END, 1 - 0.5 * (x <= 1 ? x : 2 - x))
                    out += h.run(seconds: 1.0 / 60, chunk: 256).l
                }
            }
            return out
        }
        let with = render(head2: true), without = render(head2: false)
        let h2Only = zip(with, without).map { $0 - $1 }
        // Pitch of head 2: the middle 90% of its cycle lengths, against 440 Hz (109.1 samples).
        // Allowed: the catch-up drift (2%) and re-seat crossfades nudging a zero crossing. Following
        // the moving window directly (the bug) gave cycles of 5-10 samples: a scratch.
        let cycles = cycleLengths(h2Only).sorted()
        #expect(cycles.count > 1000)
        guard cycles.count > 20 else { return }
        let lo = cycles[cycles.count * 5 / 100], hi = cycles[cycles.count * 95 / 100]
        #expect(lo > 100 && hi < 118, "head 2 pitch wanders: cycles \(lo)...\(hi) samples")
    }

    @Test func loopExtrasOnlyActInLoopMode() {
        func render(_ mode: SCPlayMode, extras: Bool) -> [Float] {
            let h = Harness()
            h.dryOnly()
            h.recordSine(seconds: 1.0)
            h.setMode(mode)
            if extras {
                h.set(SC_P_WOW, 1)
                h.set(SC_P_HISS, 1)
                h.set(SC_P_HEAD2, 1)
                h.set(SC_P_BOUNCE, 1)
            }
            return h.run(seconds: 1.5).l
        }
        #expect(render(SC_MODE_CHOP, extras: true) == render(SC_MODE_CHOP, extras: false))
    }
}
