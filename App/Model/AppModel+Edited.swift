import Foundation
import SamplerCore

/// What `updateEdited` keeps between ticks.
struct EditWatch {
    /// The tapes' edit counts (`SCTrackState.tapeEdits`) as saved; nil until a load's tapes have all landed.
    var savedTapes: [UInt32]?
    /// The counts at the last check, and the counts the tapes were last compared at (copied: once per change).
    var lastTapes: [UInt32] = []
    var comparedTapes: [UInt32]?
    var ticks = 0
}

extension AppModel {
    /// Whether the project differs from its saved state, cheaply enough to keep up while playing (`isEdited`, the
    /// Mac's edited dot): the settings are compared a few times a second; the tapes by the core's count of their
    /// edits, and copied and compared (as `hasUnsavedChanges` does, on asking) only once they have changed and settled,
    /// so a take cleared again, or a tape pasted back, counts as unchanged.
    func updateEdited() {
        editWatch.ticks += 1
        guard editWatch.ticks % 8 == 0 else { return }
        guard let savedState else { return setEdited(true) }
        let states = (0..<CoreEngine.trackCount).map { core.state(track: $0) }
        let tapes = states.map(\.tapeEdits)
        if editWatch.savedTapes == nil {
            guard pendingPastes.isEmpty, !core.pastePending else { return }
            editWatch.savedTapes = tapes
        }
        var tapesEdited = tapes != editWatch.savedTapes
        let writing = states.contains { $0.status == SC_TRACK_RECORDING || $0.status == SC_TRACK_OVERDUBBING }
        if tapesEdited, !writing, tapes == editWatch.lastTapes, editWatch.comparedTapes != tapes {
            editWatch.comparedTapes = tapes
            let now = SavedState(snapshot(name: ""), samples: (0..<CoreEngine.trackCount).map { core.copySample(track: $0) })
            if now.samples == savedState.samples {
                editWatch.savedTapes = tapes
                tapesEdited = false
            }
        }
        editWatch.lastTapes = tapes
        let settingsEdited = SavedState(snapshot(name: ""), samples: savedState.samples) != savedState
        setEdited(tapesEdited || settingsEdited)
    }

    /// The tapes as they are now are the saved ones (called as `savedState` is set); a load's still on their way to
    /// the core are counted once they land.
    func noteSavedTapes() {
        editWatch.savedTapes = pendingPastes.isEmpty && !core.pastePending
            ? (0..<CoreEngine.trackCount).map { core.state(track: $0).tapeEdits } : nil
        editWatch.comparedTapes = nil
        setEdited(false)
    }

    private func setEdited(_ edited: Bool) {
        if isEdited != edited { isEdited = edited }
    }
}
