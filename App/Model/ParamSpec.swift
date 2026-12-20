import Foundation
import SamplerCore

/// Parameter metadata, read once from the core.
struct ParamSpec: Identifiable, Sendable {
    let id: SCParamID
    let name: String
    let shortName: String
    let minValue: Float
    let maxValue: Float
    let defaultValue: Float
    let unit: SCUnit
    let isGlobal: Bool
    let isModulatable: Bool
    let isDiscrete: Bool

    init(_ id: SCParamID) {
        let info = sc_param_info(id)
        self.id = id
        name = info.name.map { String(cString: $0) } ?? "?"
        shortName = info.shortName.map { String(cString: $0) } ?? "?"
        minValue = info.minValue
        maxValue = info.maxValue
        defaultValue = info.defaultValue
        unit = info.unit
        isGlobal = info.isGlobal != 0
        isModulatable = info.isModulatable != 0
        isDiscrete = info.isDiscrete != 0
    }

    var index: Int { Int(id.rawValue) }
    var isBipolar: Bool { minValue < 0 && maxValue > 0 }
    /// A two-way Off/On choice, drawn as a switch rather than a selector.
    var isOnOff: Bool {
        unit == SC_UNIT_CHOICE && minValue == 0 && maxValue == 1 && choiceLabel(0) == "Off" && choiceLabel(1) == "On"
    }

    func toNorm(_ v: Float) -> Float { sc_param_to_norm(id, v) }
    func fromNorm(_ n: Float) -> Float { sc_norm_to_param(id, n) }

    func choiceLabel(_ index: Int) -> String? {
        sc_param_choice_label(id, Int32(index)).map { String(cString: $0) }
    }

    /// A choice (or note value) whose every value has its own label: saved by that label, not by its place in the list.
    var hasUniqueLabels: Bool {
        guard unit == SC_UNIT_CHOICE || unit == SC_UNIT_NOTE, isDiscrete, maxValue >= minValue else { return false }
        let labels = (Int(minValue)...Int(maxValue)).map { choiceLabel($0) }
        return !labels.contains(nil) && Set(labels).count == labels.count
    }

    /// The value whose label is `label`, if there is one.
    func choiceValue(labelled label: String) -> Float? {
        guard unit == SC_UNIT_CHOICE || unit == SC_UNIT_NOTE, maxValue >= minValue else { return nil }
        return (Int(minValue)...Int(maxValue)).first { choiceLabel($0) == label }.map(Float.init)
    }

    /// A musical interval of `semitones` (0...12): "UNISON", "m3", "5th", "OCT".
    static func intervalName(_ semitones: Int) -> String {
        let names = ["UNISON", "m2", "M2", "m3", "M3", "4th", "TT", "5th", "m6", "M6", "m7", "M7", "OCT"]
        let n = abs(semitones)
        return n < names.count ? names[n] : "\(n)st"
    }

    /// FILTER's value with the comb filter type: the comb's pitch, signed by its feedback polarity
    /// ("−" hollow, "+" bright).
    /// The formant filter's FILTER: the vowel it sits on, or the two it is between ("A/E") when well inside the blend.
    /// The core's order, -1 … 1: U, O, A, E, I.
    static func formatVowel(_ v: Float) -> String {
        let vowels = ["U", "O", "A", "E", "I"]
        let pos = (min(max(v, -1), 1) + 1) * 2
        let below = min(Int(pos), vowels.count - 2), t = pos - Float(below)
        if t < 0.2 { return vowels[below] }
        if t > 0.8 { return vowels[below + 1] }
        return "\(vowels[below])/\(vowels[below + 1])"
    }

    static func formatComb(_ v: Float) -> String {
        let hz = sc_comb_hz(v)
        let text = hz >= 1000 ? String(format: "%.1fk", hz / 1000) : "\(Int(hz.rounded()))Hz"
        return (v < 0 ? "−" : "+") + text
    }

    /// FILTER's value with the comb type and KEY on: the nearest note to the comb's pitch, signed by its
    /// feedback polarity ("+A3", "−C#2").
    static func formatCombNote(_ v: Float) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let midi = Int((69 + 12 * log2(Double(sc_comb_hz(v)) / 440)).rounded())
        let octave = Int((Double(midi) / 12).rounded(.down)) - 1
        return (v < 0 ? "−" : "+") + names[((midi % 12) + 12) % 12] + "\(octave)"
    }

    /// Human readable value. `synced` is only used for LFO rate params.
    func format(_ v: Float, synced: Bool = false) -> String {
        switch unit {
        case SC_UNIT_PERCENT:
            return "\(Int((v * 100).rounded()))%"
        case SC_UNIT_BIPOLAR:
            return String(format: "%+.0f%%", v * 100)
        case SC_UNIT_SPEED:
            return String(format: "%.2fx", v)
        case SC_UNIT_SEMITONES:
            if id == SC_P_PITCH_INTERVAL { return Self.intervalName(Int(v.rounded())) }
            if isDiscrete { return String(format: "%+dst", Int(v.rounded())) }
            return String(format: "%+.1fst", v)
        case SC_UNIT_MS:
            if v >= 1000 { return String(format: "%.2fs", v / 1000) }
            // Under 10 ms, a fraction shows (the compressor's ATTACK goes down to 0.5 ms).
            return v < 9.95 && abs(v - v.rounded()) > 0.05 ? String(format: "%.1fms", v) : "\(Int(v.rounded()))ms"
        case SC_UNIT_SECONDS:
            return String(format: "%.2fs", v)
        case SC_UNIT_PER_SECOND:
            return String(format: "%.0f/s", v)
        case SC_UNIT_INTEGER:
            return "\(Int(v.rounded()))"
        case SC_UNIT_CHOICE, SC_UNIT_NOTE:
            return choiceLabel(Int(v.rounded())) ?? "\(Int(v))"
        case SC_UNIT_MOD_RATE:
            var buf = [CChar](repeating: 0, count: 32)
            return buf.withUnsafeMutableBufferPointer { ptr in
                sc_describe_mod_rate(v, synced ? 1 : 0, ptr.baseAddress, Int32(ptr.count))
                return String(cString: ptr.baseAddress!)
            }
        case SC_UNIT_FILTER:
            if abs(v) < 0.01 { return "OPEN" }
            return v < 0 ? "LP \(Int((-v * 100).rounded()))" : "HP \(Int((v * 100).rounded()))"
        case SC_UNIT_PAN:
            if abs(v) < 0.01 { return "C" }
            return v < 0 ? "L\(Int((-v * 100).rounded()))" : "R\(Int((v * 100).rounded()))"
        case SC_UNIT_HZ:
            if self.id == SC_P_CRUSH_RATE && v >= maxValue - 0.5 { return "MAX" }
            // The EQ's passes are off at their outer ends.
            if (self.id == SC_P_EQ_HP_FREQ && v <= minValue * 1.0001) || (self.id == SC_P_EQ_LP_FREQ && v >= maxValue * 0.9999) {
                return "OFF"
            }
            return v >= 1000 ? String(format: "%.1fk", v / 1000) : (v < 1 ? String(format: "%.2fHz", v) : v < 10 ? String(format: "%.1fHz", v) : "\(Int(v.rounded()))Hz")
        case SC_UNIT_BITS:
            return v >= maxValue - 0.05 ? "MAX" : String(format: "%.1fbit", v)
        case SC_UNIT_DB:
            // Boost / cut (EQ gains): signed, to a tenth.
            if isBipolar { return abs(v) < 0.05 ? "0dB" : String(format: "%+.1fdB", v) }
            return String(format: "%.0fdB", v)
        case SC_UNIT_RATIO:
            return v < 9.95 ? String(format: "%.1f:1", v) : String(format: "%.0f:1", v)
        case SC_UNIT_BPM:
            return "\(Int(v.rounded())) BPM"
        default:
            return String(format: "%.2f", v)
        }
    }
}
