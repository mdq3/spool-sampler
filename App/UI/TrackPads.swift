import SamplerCore
import SwiftUI

/// Four track pads: tap to select. Shows status, mode and level.
struct TrackPads: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { t in
                TrackPad(index: t, state: model.states[t], selected: model.selectedTrack == t)
                    .onTapGesture { model.selectedTrack = t }
            }
        }
    }
}

private struct TrackPad: View {
    let index: Int
    let state: SCTrackState
    let selected: Bool

    var body: some View {
        let color = Theme.tracks[index]
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(index + 1)")
                    .font(Theme.mono(15, weight: .bold))
                Spacer()
                statusDot
            }
            Text(state.isEmpty ? "—" : modeLabel)
                .font(Theme.mono(9))
                .foregroundStyle(Theme.dim)
            LevelMeter(level: state.peak, color: color)
                .frame(height: 4)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(selected ? color.opacity(0.22) : Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? color : Theme.line, lineWidth: selected ? 1.5 : 0.5))
        .foregroundStyle(selected ? color : Color.white)
        .accessibilityElement()
        .accessibilityLabel("Track \(index + 1), \(state.statusLabel)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var modeLabel: String {
        switch state.mode {
        case SC_MODE_CHOP: "CHOP"
        case SC_MODE_GRAIN: "GRAIN"
        default: "TAPE"
        }
    }

    @ViewBuilder private var statusDot: some View {
        switch state.status {
        case SC_TRACK_RECORDING, SC_TRACK_OVERDUBBING:
            Circle().fill(Theme.record).frame(width: 8, height: 8)
        case SC_TRACK_PLAYING:
            Image(systemName: "play.fill").font(.system(size: 9))
        case SC_TRACK_STOPPED:
            Image(systemName: "stop.fill").font(.system(size: 8)).foregroundStyle(Theme.dim)
        default:
            Circle().stroke(Theme.dim, lineWidth: 1).frame(width: 8, height: 8)
        }
    }
}
