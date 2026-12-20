import Foundation
import SamplerCore
import Testing

/// The filter insert's formant type (SC_FILTER_FORMANT): FILTER picks the vowel, SIZE moves its formants, RESONANCE
/// sharpens them, and it keeps about the loudness of what goes in.
@Suite struct FormantFilterTests {
    /// A 110 Hz sawtooth: a harmonic every 110 Hz for the formants to pick out, like a voice's.
    private static func saw(_ i: Int) -> Float { 0.4 * Float(2 * (Double(i) * 110 / 48_000).truncatingRemainder(dividingBy: 1) - 1) }

    private func render(vowel: Float?, size: Float = 0, resonance: Float = 0.2) -> [Float] {
        let h = Harness()
        h.dryOnly()
        h.command(SC_CMD_RECORD)
        h.run(seconds: 1.0, input: Self.saw)
        h.command(SC_CMD_RECORD)
        if let vowel {
            h.set(SC_P_FILTER_TYPE, SC_FILTER_FORMANT)
            h.set(SC_P_FILTER, vowel)
            h.set(SC_P_FILTER_SIZE, size)
            h.set(SC_P_RESONANCE, resonance)
            h.set(SC_P_FILTER_MIX, 1)
        }
        h.run(seconds: 0.2)
        return Array(h.run(seconds: 0.5).l.suffix(19_200))
    }

    private func level(_ x: [Float], _ hz: Double) -> Double { power(x, hz, 48_000) }

    /// A (centre) is loud around 660 Hz, its first formant; I (FILTER at +1) is quiet there and loud near 1870 Hz.
    @Test func filterPicksTheVowel() {
        let a = render(vowel: 0), i = render(vowel: 1)
        #expect(level(a, 660) / level(a, 1870) > 10 * level(i, 660) / level(i, 1870))
        // U (-1) is darker than A.
        let u = render(vowel: -1)
        #expect(brightness(u) < brightness(a))
    }

    /// A larger SIZE moves every formant down: darker; a smaller one brighter.
    @Test func sizeMovesTheFormants() {
        let big = render(vowel: 0, size: 1), plain = render(vowel: 0), small = render(vowel: 0, size: -1)
        #expect(brightness(big) < brightness(plain))
        #expect(brightness(small) > brightness(plain))
    }

    /// More RESONANCE: narrower formants, so the harmonics between them drop further.
    @Test func resonanceSharpensTheFormants() {
        let soft = render(vowel: 0, resonance: 0), sharp = render(vowel: 0, resonance: 1)
        // 880 Hz lies between A's formants (650, 1080).
        #expect(level(sharp, 880) / level(sharp, 660) < 0.5 * level(soft, 880) / level(soft, 660))
    }

    /// Every vowel stays within a few dB of the input's loudness; at full RESONANCE the makeup's cap (+20 dB) can leave a
    /// sharp vowel a little quieter.
    @Test func keepsTheLoudness() {
        let dry = rms(render(vowel: nil))
        for vowel: Float in [-1, -0.5, 0, 0.5, 1] {
            for resonance: Float in [0, 0.2, 0.6, 1] {
                let change = db(rms(render(vowel: vowel, resonance: resonance)) / dry)
                #expect(abs(change) < (resonance < 1 ? 6 : 8), "vowel \(vowel), resonance \(resonance): \(change) dB")
            }
        }
    }
}
