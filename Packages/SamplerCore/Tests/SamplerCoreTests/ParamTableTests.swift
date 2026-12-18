import Foundation
import SamplerCore
import Testing

@Suite struct ParamTableTests {
    @Test func everyParamIsWellFormed() {
        for i in 0..<Int(SC_PARAM_COUNT.rawValue) {
            let info = sc_param_info(param(i))
            #expect(info.name != nil, "param \(i) has no name")
            #expect(info.minValue < info.maxValue, "param \(i) range")
            #expect(info.defaultValue >= info.minValue && info.defaultValue <= info.maxValue, "param \(i) default")
            #expect((info.isGlobal != 0) == (i >= Int(SC_TRACK_PARAM_COUNT.rawValue)))
            let n = sc_param_to_norm(param(i), info.defaultValue)
            let back = sc_norm_to_param(param(i), n)
            #expect(abs(back - info.defaultValue) < 1e-3 * (info.maxValue - info.minValue) + 1e-5, "param \(i) round trip")
        }
    }

    /// Every choice has a label for each of its values (an LFO's DEST is labelled by its destinations, from 1).
    @Test func everyChoiceIsLabelled() {
        for i in 0..<Int(SC_PARAM_COUNT.rawValue) {
            let info = sc_param_info(param(i))
            guard info.unit == SC_UNIT_CHOICE else { continue }
            for v in Int32(info.minValue)...Int32(info.maxValue) {
                #expect(sc_param_choice_label(param(i), v) != nil, "param \(i) (\(String(cString: info.name))) value \(v)")
            }
            #expect(sc_param_choice_label(param(i), Int32(info.maxValue) + 1) == nil, "param \(i) has a label past its range")
        }
    }

    @Test func modDestinationsAreModulatable() {
        let count = sc_mod_dest_count()
        #expect(count > 10)
        for i in 1...count {
            #expect(sc_param_info(sc_mod_dest_param(i)).isModulatable != 0)
        }
        #expect(sc_param_info(sc_mod_param(0, SC_MOD_DEST)).maxValue == Float(count))
        // No "none": every LFO aims somewhere, the first destination by default (its ON switch turns it off).
        let dest = sc_param_info(sc_mod_param(2, SC_MOD_DEST))
        #expect(dest.minValue == 1 && dest.defaultValue == 1)
        #expect(sc_param_choice_label(sc_mod_param(2, SC_MOD_DEST), 0) == nil)
        #expect(String(cString: sc_param_choice_label(sc_mod_param(2, SC_MOD_DEST), 1)) == "Speed")
    }

    @Test func modRateDescriptions() {
        var buf = [CChar](repeating: 0, count: 32)
        sc_describe_mod_rate(0.5, 1, &buf, 32)
        #expect(String(cString: buf).hasSuffix("loop"))
        sc_describe_mod_rate(0.5, 0, &buf, 32)
        #expect(String(cString: buf).hasSuffix("Hz"))
    }
}
