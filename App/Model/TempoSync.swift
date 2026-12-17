import Foundation
import SamplerCore

/// A take's place on the tempo grid (`SCTake`): the tempo and meter it was recorded at, and the beats its tape holds.
/// Kept with the tape through copy / paste, the edits that keep its beats, and saved projects.
struct TakeGrid: Codable, Sendable, Equatable {
    var bpm: Float
    var meter: Int
    var beats: Int

    init(bpm: Float, meter: Int, beats: Int) {
        self.bpm = bpm
        self.meter = meter
        self.beats = beats
    }

    /// The core's grid, or nil when it has none.
    init?(_ take: SCTake) {
        guard take.bpm > 0, take.beats > 0 else { return nil }
        self.init(bpm: take.bpm, meter: Int(take.meter), beats: Int(take.beats))
    }

    var core: SCTake { SCTake(bpm: bpm, meter: Int32(meter), beats: Int32(beats)) }

    /// Quarter notes in the whole tape (x/8 meters count eighths).
    var quarters: Double { Double(beats) * (sc_meter_unit(Int32(meter)) == 8 ? 0.5 : 1) }

    /// The grid of what is left after trimming the tape to `fraction` of its length: kept only if that is still
    /// whole beats (near enough: the calipers aren't snapped), its tempo then set by the frames actually kept.
    func trimmed(to fraction: Double) -> TakeGrid? {
        let exact = Double(beats) * fraction
        let whole = exact.rounded()
        guard whole >= 1, abs(exact - whole) < 0.02 else { return nil }
        return TakeGrid(bpm: Float(Double(bpm) * whole / exact), meter: meter, beats: Int(whole))
    }
}

/// How a track with a grid sits against the clock.
enum TrackSync: Equatable {
    /// Its tempo is the clock's (or twice, half… as fast), and each pass is whole bars of the clock's meter (or an
    /// even part of one).
    case locked
    /// It plays at another tempo than the clock's.
    case offTempo
    /// In tempo, but a pass isn't whole bars of the clock's meter: bar launches and count-ins fall mid-phrase.
    case offMeter
}

extension AppModel {
    /// The track's tape's grid, if it has one.
    func takeGrid(_ track: Int) -> TakeGrid? {
        states[track].isEmpty ? nil : TakeGrid(states[track].take)
    }

    /// The tempo the track's tape plays at: its take's, times its SPEED (unmodulated). Nil without a grid, or with
    /// the tape stood still.
    func trackTempo(_ track: Int) -> Double? {
        guard let g = takeGrid(track) else { return nil }
        let speed = abs(Double(value(SC_P_SPEED, track: track)))
        guard speed > 0.001 else { return nil }
        return Double(g.bpm) * speed
    }

    /// How far a clock tempo is from a track tempo: the nearest octave (clock = track x 2^octave, within ±2) and the
    /// ratio left over.
    private static func octave(clock: Double, track: Double) -> (octave: Int, rest: Double) {
        let ratio = clock / track
        let k = max(-2, min(2, Int(log2(ratio).rounded())))
        return (k, ratio / pow(2, Double(k)))
    }

    /// Off by less than this (as a ratio) still counts as the same tempo: a tenth of a percent, about 2 cents.
    static let tempoTolerance = 0.001

    /// How the track sits against the clock; nil when it has no grid (or its tape stands still).
    func trackSync(_ track: Int) -> TrackSync? {
        guard let g = takeGrid(track), let tempo = trackTempo(track) else { return nil }
        let clock = Double(value(SC_G_TEMPO))
        let (k, rest) = Self.octave(clock: clock, track: tempo)
        guard abs(rest - 1) < Self.tempoTolerance else { return .offTempo }
        // A pass, in the clock's bars.
        let meter = Int32(value(SC_G_METER).rounded())
        let barQuarters = Double(sc_meter_beats(meter)) * (sc_meter_unit(meter) == 8 ? 0.5 : 1)
        let bars = g.quarters * pow(2, Double(k)) / barQuarters
        let whole: Bool
        if bars >= 1 {
            whole = abs(bars - bars.rounded()) < 0.01
        } else { // a part of a bar: a half, a quarter…
            let parts = 1 / bars
            whole = abs(parts - parts.rounded()) < 0.01 && Int(parts.rounded()).nonzeroBitCount == 1
        }
        return whole ? .locked : .offMeter
    }

    /// The track's tempo as shown: whole BPM, or to a tenth when it isn't one ("97", "145.5").
    func trackTempoText(_ track: Int) -> String? {
        trackTempo(track).map(Self.tempoText)
    }

    static func tempoText(_ bpm: Double) -> String {
        abs(bpm - bpm.rounded()) < 0.05 ? "\(Int(bpm.rounded()))" : String(format: "%.1f", bpm)
    }

    /// The time signature a track was recorded in ("3/4"), if it has a grid.
    func takeMeterText(_ track: Int) -> String? {
        takeGrid(track).map { "\(sc_meter_beats(Int32($0.meter)))/\(sc_meter_unit(Int32($0.meter)))" }
    }

    /// The tempo and meter "Set Tempo from Track" would set: the track's tempo (doubled or halved into TEMPO's range),
    /// to the whole BPM, and its take's meter.
    func clockFromTrack(_ track: Int) -> (bpm: Float, meter: Int)? {
        guard let g = takeGrid(track), let tempo = trackTempo(track) else { return nil }
        let s = spec(SC_G_TEMPO)
        var target = tempo
        while target > Double(s.maxValue) { target /= 2 }
        while target < Double(s.minValue) { target *= 2 }
        return (min(s.maxValue, max(s.minValue, Float(target.rounded()))), g.meter)
    }

    /// Sets the clock to the track: its tempo and its take's meter. TEMPO is whole BPM, so the track's SPEED takes up
    /// the rest (a fraction of a percent at most) to land exactly on it.
    func setClockFromTrack(_ track: Int) {
        guard let (bpm, meter) = clockFromTrack(track), let tempo = trackTempo(track) else { return }
        set(SC_G_TEMPO, bpm)
        set(SC_G_METER, Float(meter))
        let (_, rest) = Self.octave(clock: Double(bpm), track: tempo)
        if abs(rest - 1) > 1e-6 { set(SC_P_SPEED, value(SC_P_SPEED, track: track) * Float(rest), track: track) }
    }

    /// The SPEED that "Fit Speed to Tempo" would set: the take's tempo onto the clock's, at whichever octave (twice,
    /// half… as fast) lies nearest the speed now, in its direction. Nil without a grid, or if none fits SPEED's range.
    func speedToFitClock(_ track: Int) -> Float? {
        guard let g = takeGrid(track) else { return nil }
        let s = spec(SC_P_SPEED)
        let now = value(SC_P_SPEED, track: track)
        let sign: Float = now < 0 ? -1 : 1
        let current = abs(now) > 0.001 ? Double(abs(now)) : 1
        let base = Double(value(SC_G_TEMPO)) / Double(g.bpm)
        let candidates = (-3...3).map { base * pow(2, Double($0)) }.filter { $0 <= Double(s.maxValue) && $0 >= 0.01 }
        guard let best = candidates.min(by: { abs(log2($0 / current)) < abs(log2($1 / current)) }) else { return nil }
        return sign * Float(best)
    }

    /// Sets the track's SPEED so its tape plays at the clock's tempo (see `speedToFitClock`).
    func fitTrackToClock(_ track: Int) {
        guard let speed = speedToFitClock(track) else { return }
        set(SC_P_SPEED, speed, track: track)
    }

    /// The SPEED "Stretch to Clock" would set with KEEP PITCH on: the take's tempo onto the clock's, at whichever
    /// octave lies nearest 1x (the least stretch sounds best), in SPEED's direction. Nil without a grid, in Chop mode
    /// (which doesn't keep pitch yet), or if none fits the range KEEP PITCH works in.
    func stretchToFitClock(_ track: Int) -> Float? {
        guard let g = takeGrid(track),
              SCPlayMode(rawValue: UInt32(value(SC_P_MODE, track: track))) != SC_MODE_CHOP else { return nil }
        let s = spec(SC_P_SPEED)
        let sign: Float = value(SC_P_SPEED, track: track) < 0 ? -1 : 1
        let base = Double(value(SC_G_TEMPO)) / Double(g.bpm)
        let candidates = (-3...3).map { base * pow(2, Double($0)) }
            .filter { $0 <= Double(s.maxValue) && $0 >= Self.keepPitchMinSpeed }
        guard let best = candidates.min(by: { abs(log2($0)) < abs(log2($1)) }) else { return nil }
        return sign * Float(best)
    }

    /// Turns KEEP PITCH on and sets SPEED so the tape plays at the clock's tempo in its own key (see
    /// `stretchToFitClock`).
    func stretchTrackToClock(_ track: Int) {
        guard let speed = stretchToFitClock(track) else { return }
        set(SC_P_KEEP_PITCH, 1, track: track)
        set(SC_P_SPEED, speed, track: track)
    }

    /// Below this |SPEED| the core plays the tape as it is, KEEP PITCH or not (`kKeepPitchMinSpeed` in Track.cpp).
    static let keepPitchMinSpeed = 0.125
}
