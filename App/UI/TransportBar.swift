import SamplerCore
import SwiftUI

/// Record/overdub, play/pause, stop (back to the loop start), clear (confirmed). The record source (input or resample)
/// is on the TAPE page; the source mode is chosen from the mode row on the source page.
struct TransportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let st = model.selectedState
        let accent = Theme.ui
        HStack(spacing: 8) {
            PadButton(title: recordTitle(st), systemImage: "circle.fill",
                      tint: Theme.record, lit: (st.isWriting || st.isCountingIn) && !st.isFinishing, height: 64) {
                model.command(SC_CMD_RECORD)
            }
            .disabled(st.isFinishing) // finishing the bar: greyed until it stops on the bar line
            PadButton(title: st.isCued ? "CUED" : st.isRunning ? "PAUSE" : "PLAY",
                      systemImage: st.isRunning && !st.isCued ? "pause.fill" : "play.fill",
                      tint: accent, lit: st.isRunning || st.isCued, litFill: Theme.transportLit, height: 64) {
                model.command(SC_CMD_PLAY)
            }
            .disabled(st.isEmpty || st.isFinishing)
            PadButton(title: "STOP", systemImage: "stop.fill", tint: accent, lit: false, height: 64) {
                model.command(SC_CMD_STOP)
            }
            .disabled(st.isEmpty || st.isFinishing)
            ClearButton(trackNumber: model.selectedTrack + 1) { model.clearTrack() }
                .disabled(st.isEmpty)
        }
    }

    private func recordTitle(_ st: SCTrackState) -> String {
        if st.isCountingIn { return "IN \(st.countIn)" } // REC again cancels it
        return switch st.status {
        case SC_TRACK_EMPTY, SC_TRACK_RECORDING: "REC"
        default: "DUB"
        }
    }
}

struct PadButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let lit: Bool
    /// Fill when lit, if not the tint (the tint still colours the unlit icon and label).
    var litFill: Color? = nil
    var height: CGFloat = 52
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage).font(.system(size: 14, weight: .semibold))
                Text(title).font(Theme.mono(10, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(lit ? (litFill == nil ? Theme.onAccent : Theme.onTransportLit)
                             : (isEnabled ? tint : Theme.dim.opacity(0.5)))
            .background(lit ? (litFill ?? tint) : Theme.panel, in: RoundedRectangle(cornerRadius: 10))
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
                .frame(width: 56, height: 64)
                .foregroundStyle(isEnabled ? Theme.record : Theme.dim.opacity(0.5))
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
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
