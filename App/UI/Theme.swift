import SamplerCore
import SwiftUI

enum Theme {
    // "Quiet chrome": neutral controls in bone white; muted track colours appear only where they
    // carry meaning (the audio itself, and which knobs belong to the selected track).
    static let background = hex(0x0F0F0F)
    static let bar = hex(0x171717)
    static let panel = hex(0x1E1E1E)
    static let panelHi = hex(0x2A2A2A)
    static let line = hex(0x3A3A3A)
    static let dim = hex(0x868686)
    static let record = hex(0xE5484D)
    /// Selection and chrome: tabs, selected pad, lit transport buttons.
    static let ui = hex(0xECE8E1)
    /// Parameters shared by all tracks.
    static let global = hex(0xECE8E1)

    static let tracks: [Color] = [
        hex(0xC99A5B), // muted amber
        hex(0x7F9CC0), // steel blue
        hex(0xB98597), // dusty rose
        hex(0x74A688), // sage green
    ]

    private static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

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
