import SamplerCore
import SwiftUI

/// Record/overdub, play/pause, stop (back to the loop start), clear (confirmed). The record source (input or resample)
/// is on the TAPE page; the source mode is chosen from the mode row on the source page.
struct TransportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let st = model.selectedState
        let accent = Theme.tracks[model.selectedTrack]
        HStack(spacing: 8) {
            PadButton(title: recordTitle(st), systemImage: "circle.fill",
                      tint: Theme.record, lit: st.isWriting) {
                model.command(SC_CMD_RECORD)
            }
            PadButton(title: st.isRunning ? "PAUSE" : "PLAY",
                      systemImage: st.isRunning ? "pause.fill" : "play.fill",
                      tint: accent, lit: st.isRunning) {
                model.command(SC_CMD_PLAY)
            }
            .disabled(st.isEmpty)
            PadButton(title: "STOP", systemImage: "stop.fill", tint: accent, lit: false) {
                model.command(SC_CMD_STOP)
            }
            .disabled(st.isEmpty)
            ClearButton(trackNumber: model.selectedTrack + 1) { model.clearTrack() }
                .disabled(st.isEmpty)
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

/// Trash button; asks for confirmation so a loop can't be wiped by accident.
struct ClearButton: View {
    let trackNumber: Int
    let action: () -> Void
    @State private var confirming = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            confirming = true
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 56, height: 52)
                .foregroundStyle(isEnabled ? Theme.record : Theme.dim.opacity(0.5))
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear track \(trackNumber)")
        .alert("Delete Track \(trackNumber) Sample?", isPresented: $confirming) {
            Button("Delete", role: .destructive, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The recorded sample on this track will be erased. This can't be undone.")
        }
    }
}
