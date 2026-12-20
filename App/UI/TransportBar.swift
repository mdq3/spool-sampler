import SamplerCore
import SwiftUI

/// Record/overdub and clear (confirmed) for the selected track; play/pause and stop (back to the loop start) for every
/// track. The record source (input or resample) is on the TAPE page; the source mode is chosen from the mode row on the
/// source page.
struct TransportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let st = model.selected.status
        let accent = Theme.ui
        HStack(spacing: 8) {
            PadButton(title: recordTitle(st), systemImage: "circle.fill",
                      tint: Theme.record, lit: (st.isWriting || st.isCountingIn) && !st.isFinishing, height: 64) {
                model.transport(SC_CMD_RECORD)
            }
            .disabled(st.isFinishing) // finishing the bar: greyed until it stops on the bar line
            .help("Record or overdub the selected track (R)") // the keys: AppModel.handleKey
            // PLAY / STOP drive every track at once; solo or mute to hear one alone.
            let states = model.tracks.map(\.status)
            let pauses = model.playPauses
            let anyRunning = states.contains { $0.isRunning }
            let anyCued = states.contains { $0.isCued }
            let allEmpty = states.allSatisfy(\.isEmpty)
            PadButton(title: pauses ? "PAUSE" : anyCued && !model.hasOpenTake ? "CUED" : "PLAY",
                      systemImage: pauses ? "pause.fill" : "play.fill",
                      tint: accent, lit: anyRunning || anyCued, litFill: Theme.transportLit, height: 64) {
                model.playPressed()
            }
            .disabled(allEmpty)
            .accessibilityLabel(pauses ? "Pause all tracks" : "Play all tracks")
            .help("Play or pause every track (Space)")
            PadButton(title: "STOP", systemImage: "stop.fill", tint: accent, lit: false, height: 64) {
                model.stopAll()
            }
            .disabled(allEmpty)
            .accessibilityLabel("Stop all tracks")
            .help("Stop every track, back to its loop start (S)")
            ClearButton(trackNumber: model.selectedTrack + 1) { model.clearTrack() }
                .disabled(st.isEmpty)
        }
    }

    private func recordTitle(_ st: TrackStatus) -> String {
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
                Image(systemName: systemImage).font(Theme.Fonts.icon)
                Text(title).font(Theme.Fonts.button)
            }
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(lit ? (litFill == nil ? Theme.onAccent : Theme.onTransportLit)
                             : (isEnabled ? tint : Theme.dim.opacity(0.5)))
            .background(lit ? (litFill ?? tint) : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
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
                .font(Theme.Fonts.icon)
                .frame(width: 56, height: 64)
                .foregroundStyle(isEnabled ? Theme.record : Theme.dim.opacity(0.5))
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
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
