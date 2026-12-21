import Foundation
import SamplerCore
import Testing

/// Grain SHAPE (where each grain peaks), REVERSE (the chance a grain plays backwards) and PITCH SPRAY (random detune
/// per grain), measured on single grains: sparse enough that they never overlap.
@Suite struct GrainShapeTests {
    /// A track playing grains of what `input` recorded (1 s), one a second, each `sizeMs` long, all from the middle.
    private func harness(sizeMs: Float, density: Float = 1, input: ((Harness) -> (Int) -> Float)? = nil) -> Harness {
        let h = Harness()
        h.dryOnly()
        if let input {
            h.command(SC_CMD_RECORD)
            h.run(seconds: 1.0, input: input(h))
            h.command(SC_CMD_RECORD)
        } else {
            h.recordSine(seconds: 1.0)
        }
        h.setMode(SC_MODE_GRAIN)
        h.set(SC_P_GRAIN_POS, 0.5)
        h.set(SC_P_GRAIN_SPRAY, 0)
        h.set(SC_P_GRAIN_SPREAD, 0)
        h.set(SC_P_GRAIN_SIZE, sizeMs)
        h.set(SC_P_GRAIN_DENSITY, density)
        return h
    }

    /// The grains in `x`: runs of sound between silences, leaving out any cut off by either end.
    private func grains(_ x: [Float]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?, last = 0
        for (i, v) in x.enumerated() where abs(v) > 1e-5 {
            if let s = start, i - last > 480 {
                out.append(s..<(last + 1))
                start = i
            } else if start == nil {
                start = i
            }
            last = i
        }
        return out.filter { $0.lowerBound > 0 }
    }

    /// Where a grain is loudest, as a fraction of its length (5 ms RMS blocks).
    private func peakAt(_ g: ArraySlice<Float>) -> Double {
        let block = 240
        var best = 0, bestRms: Float = 0
        var i = g.startIndex
        while i + block <= g.endIndex {
            let r = rms(g[i..<(i + block)])
            if r > bestRms { bestRms = r; best = i - g.startIndex + block / 2 }
            i += block
        }
        return Double(best) / Double(g.count)
    }

    private func zeroCrossings(_ x: ArraySlice<Float>) -> Int {
        zip(x, x.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
    }

    @Test func shapeMovesThePeakAndKeepsTheLevel() {
        var energy: [Float: Double] = [:]
        for (shape, range) in [(Float(-1), 0.0...0.12), (0, 0.4...0.6), (1, 0.88...1.0)] {
            let h = harness(sizeMs: 300)
            h.set(SC_P_GRAIN_SHAPE, shape)
            let out = h.run(seconds: 3.5).l
            let gs = grains(out)
            #expect(gs.count >= 2, "shape \(shape)")
            for g in gs {
                let at = peakAt(out[g])
                #expect(range.contains(at), "shape \(shape): peak at \(at)")
            }
            energy[shape] = gs.map { out[$0].reduce(0.0) { $0 + Double($1 * $1) } }.reduce(0, +) / Double(gs.count)
        }
        // Half a Hann either side of the peak: the same area as a plain Hann, so about the same level.
        for shape: Float in [-1, 1] {
            #expect(abs(10 * log10(energy[shape]! / energy[0]!)) < 1, "shape \(shape)")
        }
    }

    /// The sharp side of a skewed grain still fades: no click at its start (-1) or end (+1).
    @Test func skewedGrainsDoNotClick() {
        for shape: Float in [-1, 1] {
            let h = harness(sizeMs: 300)
            h.set(SC_P_GRAIN_SHAPE, shape)
            let out = h.run(seconds: 3.5).l
            let jump = zip(out, out.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            // A 0.5 sine at 440 Hz moves at most ~0.03 a sample; a click would jump far more.
            #expect(jump < 0.04, "shape \(shape)")
        }
    }

    /// A rising chirp: forward grains rise, reversed ones fall, over the same stretch of tape.
    @Test func reverseReadsTheSameStretchBackwards() {
        let chirp: (Harness) -> (Int) -> Float = { h in
            { i in
                let t = Double(i) / h.sampleRate
                return 0.5 * Float(sin(2 * .pi * 200 * (pow(10, t) - 1) / log(10)))
            }
        }
        func crossings(reverse: Float) -> [(first: Int, second: Int)] {
            let h = harness(sizeMs: 300, input: chirp)
            h.set(SC_P_GRAIN_REVERSE, reverse)
            let out = h.run(seconds: 3.5).l
            return grains(out).map { g in
                let mid = (g.lowerBound + g.upperBound) / 2
                return (zeroCrossings(out[g.lowerBound..<mid]), zeroCrossings(out[mid..<g.upperBound]))
            }
        }
        let fwd = crossings(reverse: 0), rev = crossings(reverse: 1)
        #expect(fwd.count >= 2 && rev.count >= 2)
        #expect(fwd.allSatisfy { $0.second > $0.first * 5 / 4 })
        #expect(rev.allSatisfy { $0.first > $0.second * 5 / 4 })
        let f = fwd[0].first + fwd[0].second, r = rev[0].first + rev[0].second
        #expect(abs(Double(f - r)) < 0.1 * Double(f), "forward \(f), reverse \(r) crossings")
    }

    /// REVERSE at 50%: some grains each way.
    @Test func reverseIsAChancePerGrain() {
        let chirp: (Harness) -> (Int) -> Float = { h in
            { i in 0.5 * Float(sin(2 * .pi * 200 * (pow(10, Double(i) / h.sampleRate) - 1) / log(10))) }
        }
        let h = harness(sizeMs: 150, density: 3, input: chirp)
        h.set(SC_P_GRAIN_REVERSE, 0.5)
        let out = h.run(seconds: 8).l
        let gs = grains(out)
        let backwards = gs.filter { g in
            let mid = (g.lowerBound + g.upperBound) / 2
            return zeroCrossings(out[g.lowerBound..<mid]) > zeroCrossings(out[mid..<g.upperBound])
        }.count
        #expect(gs.count >= 15)
        #expect(backwards >= gs.count / 5 && backwards <= gs.count * 4 / 5, "\(backwards) of \(gs.count)")
    }

    /// Each grain's pitch (from its zero crossings) of the recorded 440 Hz sine.
    private func grainPitches(spray: Float) -> [Double] {
        let h = harness(sizeMs: 150, density: 2)
        h.set(SC_P_GRAIN_PITCH_SPRAY, spray)
        let out = h.run(seconds: 8).l
        return grains(out).map { g in Double(zeroCrossings(out[g])) / 2 / (Double(g.count) / h.sampleRate) }
    }

    @Test func pitchSprayDetunesEachGrainWithinItsReach() {
        let plain = grainPitches(spray: 0)
        #expect(plain.count >= 10)
        #expect(plain.allSatisfy { abs($0 - 440) < 15 }, "\(plain)")
        let sprayed = grainPitches(spray: 12)
        #expect(sprayed.count >= 10)
        #expect(sprayed.allSatisfy { $0 > 220 * 0.95 && $0 < 880 * 1.05 }, "\(sprayed)")
        #expect(sprayed.max()! / sprayed.min()! > 1.4, "\(sprayed)")
    }
}
