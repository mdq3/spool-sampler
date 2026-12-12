import SamplerCore
import SwiftUI

enum Theme {
    static let background = Color(red: 0.055, green: 0.055, blue: 0.063)
    static let panel = Color(white: 0.11)
    static let panelHi = Color(white: 0.17)
    static let line = Color(white: 0.24)
    static let dim = Color(white: 0.5)
    static let record = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let freeze = Color(red: 0.45, green: 0.85, blue: 1.0)
    static let global = Color(white: 0.92)

    static let tracks: [Color] = [
        Color(red: 1.00, green: 0.58, blue: 0.20), // amber
        Color(red: 0.30, green: 0.88, blue: 0.72), // mint
        Color(red: 0.98, green: 0.42, blue: 0.68), // pink
        Color(red: 0.72, green: 0.86, blue: 0.30), // lime
    ]

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension SCTrackState {
    var statusLabel: String {
        switch status {
        case SC_TRACK_RECORDING: "REC"
        case SC_TRACK_PLAYING: "PLAY"
        case SC_TRACK_OVERDUBBING: "DUB"
        case SC_TRACK_STOPPED: "STOP"
        default: "EMPTY"
        }
    }

    var isWriting: Bool { status == SC_TRACK_RECORDING || status == SC_TRACK_OVERDUBBING }
    var isEmpty: Bool { status == SC_TRACK_EMPTY }
    var isRunning: Bool { status == SC_TRACK_PLAYING || status == SC_TRACK_OVERDUBBING }
}
