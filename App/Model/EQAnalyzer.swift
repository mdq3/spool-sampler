import Accelerate
import Foundation
import SamplerCore

/// The EQ panel's spectrum analyser: the signal into and out of a track's EQ (`sc_eq_scope`) as levels in dB
/// at `frequencies` (log spaced over the graph's 20 Hz – 20 kHz), rising quickly and falling slowly between frames
/// like an analyser's bars. A full-scale sine reads 0 dB at its frequency.
final class EQAnalyzer {
    struct Spectrum: Equatable {
        var pre: [Float] = []
        var post: [Float] = []
    }

    static let minHz: Float = 20
    static let maxHz: Float = 20000
    static let pointCount = 160
    static let frequencies: [Float] = (0..<pointCount).map {
        minHz * pow(maxHz / minHz, Float($0) / Float(pointCount - 1))
    }
    /// The quietest level shown (silence reads this).
    static let floorDB: Float = -96

    private let n = Int(SC_SCOPE_SAMPLES)
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let windowSum: Float
    private var spectrum = Spectrum()
    private var track: Int?

    init() {
        log2n = vDSP_Length(log2(Double(n)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = w
        windowSum = w.reduce(0, +)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// The next frame from the latest samples either side of `track`'s EQ (each `SC_SCOPE_SAMPLES` long).
    func analyze(pre: [Float], post: [Float], track: Int, sampleRate: Double) -> Spectrum {
        if track != self.track {
            self.track = track
            spectrum = Spectrum() // another track: start from its own levels
        }
        spectrum.pre = smooth(spectrum.pre, levels(pre, sampleRate: Float(sampleRate)))
        spectrum.post = smooth(spectrum.post, levels(post, sampleRate: Float(sampleRate)))
        return spectrum
    }

    /// Rises in two frames, falls by about a third of the way each frame.
    private func smooth(_ old: [Float], _ new: [Float]) -> [Float] {
        guard old.count == new.count else { return new }
        return zip(old, new).map { o, v in v > o ? o + (v - o) * 0.6 : o + (v - o) * 0.3 }
    }

    /// dB at each display frequency: the mean power of the FFT bins around it, or interpolated between the two
    /// nearest bins where the display points are closer together than the bins (the lows). Unsmoothed: one frame of
    /// `SC_SCOPE_SAMPLES` samples (the reverb's spectrogram uses it too).
    func levels(_ x: [Float], sampleRate: Float) -> [Float] {
        guard x.count == n else { return [Float](repeating: Self.floorDB, count: Self.pointCount) }
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(x, 1, window, 1, &windowed, 1, vDSP_Length(n))
        let half = n / 2
        var real = [Float](repeating: 0, count: half), imag = real, power = real
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
            }
        }
        power[0] = 0 // DC and Nyquist, packed together
        // zrip's output is twice the DFT, so a sine of amplitude A has |X| = A * sum(window).
        let scale = 1 / (windowSum * windowSum)
        let binHz = sampleRate / Float(n)
        let freqs = Self.frequencies
        return freqs.indices.map { i in
            let f = freqs[i]
            let lo = i > 0 ? sqrt(freqs[i - 1] * f) : f / 1.03
            let hi = i < freqs.count - 1 ? sqrt(freqs[i + 1] * f) : f * 1.03
            let b0 = max(1, Int((lo / binHz).rounded(.up))), b1 = min(half - 1, Int((hi / binHz).rounded(.down)))
            let p: Float
            if b1 >= b0 {
                p = power[b0...b1].reduce(0, +) / Float(b1 - b0 + 1)
            } else {
                let pos = min(Float(half - 2), max(1, f / binHz))
                let k = Int(pos), t = pos - Float(k)
                p = power[k] * (1 - t) + power[k + 1] * t
            }
            return max(Self.floorDB, 10 * log10(max(p * scale, 1e-12)))
        }
    }
}
