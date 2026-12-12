import SamplerCore
import SwiftUI

/// Record/overdub, play/stop, retrigger, clear (hold), freeze; plus mode and record-source selectors.
struct TransportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let st = model.selectedState
        let accent = Theme.tracks[model.selectedTrack]
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PadButton(title: recordTitle(st), systemImage: "circle.fill",
                          tint: Theme.record, lit: st.isWriting) {
                    model.command(SC_CMD_RECORD)
                }
                PadButton(title: st.isRunning ? "STOP" : "PLAY",
                          systemImage: st.isRunning ? "stop.fill" : "play.fill",
                          tint: accent, lit: st.isRunning) {
                    model.command(SC_CMD_PLAY)
                }
                .disabled(st.isEmpty)
                PadButton(title: "RETRIG", systemImage: "backward.end.fill", tint: accent, lit: false) {
                    model.command(SC_CMD_RETRIGGER)
                }
                .disabled(st.isEmpty)
                PadButton(title: "FREEZE", systemImage: "snowflake", tint: Theme.freeze, lit: model.isFrozen) {
                    model.toggleFreeze()
                }
            }
            HStack(spacing: 8) {
                Segmented(options: ["TAPE", "CHOP", "GRAIN"],
                          selected: Int(model.mode.rawValue), accent: accent) {
                    model.setMode(SCPlayMode(rawValue: UInt32($0)))
                }
                Segmented(options: ["IN", "RESAMPLE"], selected: model.resampling ? 1 : 0, accent: Theme.record) { _ in
                    model.toggleRecordSource()
                }
                .frame(width: 130)
                ClearButton { model.command(SC_CMD_CLEAR) }
                    .disabled(st.isEmpty)
            }
        }
    }

    private func recordTitle(_ st: SCTrackState) -> String {
        switch st.status {
        case SC_TRACK_EMPTY: "REC"
        case SC_TRACK_RECORDING: "LOOP"
        default: "DUB"
        }
    }
}

struct PadButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let lit: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage).font(.system(size: 14, weight: .semibold))
                Text(title).font(Theme.mono(10, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(lit ? Color.black : (isEnabled ? tint : Theme.dim.opacity(0.5)))
            .background(lit ? tint : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

struct Segmented: View {
    let options: [String]
    let selected: Int
    let accent: Color
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                Button {
                    onSelect(i)
                } label: {
                    Text(options[i])
                        .font(Theme.mono(10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .foregroundStyle(i == selected ? Color.black : Theme.dim)
                        .background(i == selected ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Hold to clear, so a loop can't be wiped by accident.
struct ClearButton: View {
    let action: () -> Void
    @State private var holding = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text("HOLD\nCLEAR")
            .font(Theme.mono(8, weight: .semibold))
            .multilineTextAlignment(.center)
            .frame(width: 56, height: 34)
            .foregroundStyle(holding ? Color.black : (isEnabled ? Theme.record : Theme.dim.opacity(0.5)))
            .background(holding ? Theme.record : Theme.panel, in: RoundedRectangle(cornerRadius: 8))
            .onLongPressGesture(minimumDuration: 0.6) {
                action()
            } onPressingChanged: { holding = $0 && isEnabled }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
