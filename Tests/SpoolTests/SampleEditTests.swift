import SamplerCore
import Testing
@testable import Spool

/// Trim / reverse / normalize / copy-paste on a track's tape (track pad menu).
@MainActor
@Suite struct SampleEditTests {
    @Test func editsNeedAFinishedSample() {
        let m = AppModel.offline()
        #expect(!m.edits.canEdit(0))
        m.command(SC_CMD_RECORD, track: 0)
        m.render(seconds: 0.2)
        #expect(m.status(0) == SC_TRACK_RECORDING)
        #expect(!m.edits.canEdit(0))
        m.command(SC_CMD_RECORD, track: 0)
        m.settle()
        #expect(m.edits.canEdit(0))
    }

    @Test func trimNeedsCalipersInside() {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        #expect(!m.edits.canTrim(0))
        m.set(SC_P_END, 0.8, track: 0)
        #expect(m.edits.canTrim(0))
    }

    @Test(arguments: [false, true])
    func trimKeepsWhatIsBetweenTheCalipers(crossed: Bool) throws {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.set(SC_P_START, crossed ? 0.75 : 0.25, track: 0)
        m.set(SC_P_END, crossed ? 0.25 : 0.75, track: 0)
        let before = try #require(m.core.copySample(track: 0))
        let n = before.left.count
        let from = Int((0.25 * Double(n)).rounded()), to = Int((0.75 * Double(n)).rounded())

        m.edits.trim(0)
        m.settle()
        let after = try #require(m.core.copySample(track: 0))

        #expect(after.left.count == to - from)
        // The new seam is faded in and out; the middle is the original audio, untouched.
        #expect(after.left.first == 0)
        #expect(abs(after.left.last ?? 1) < 0.01)
        let mid = (to - from) / 2
        #expect(after.left[mid] == before.left[from + mid])
        #expect(after.right[mid] == before.right[from + mid])
        // The calipers open to the whole of the new sample, and it keeps playing.
        #expect(m.value(SC_P_START, track: 0) == ParamSpec(SC_P_START).defaultValue)
        #expect(m.value(SC_P_END, track: 0) == ParamSpec(SC_P_END).defaultValue)
        #expect(m.status(0) == SC_TRACK_PLAYING)
    }

    @Test func reverseMirrorsTheSampleAndCalipers() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.set(SC_P_START, 0.2, track: 0)
        m.set(SC_P_END, 0.6, track: 0)
        let before = try #require(m.core.copySample(track: 0))

        m.edits.reverse(0)
        m.settle()
        let after = try #require(m.core.copySample(track: 0))

        #expect(after.left == Array(before.left.reversed()))
        #expect(after.right == Array(before.right.reversed()))
        #expect(approxEqual(m.value(SC_P_START, track: 0), 0.4))
        #expect(approxEqual(m.value(SC_P_END, track: 0), 0.8))
        #expect(m.status(0) == SC_TRACK_PLAYING)
    }

    @Test func normalizeRaisesThePeakAndKeepsCalipers() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.set(SC_P_START, 0.1, track: 0)
        m.set(SC_P_END, 0.7, track: 0)
        m.command(SC_CMD_STOP, track: 0)
        m.render(seconds: 0.5)
        #expect(m.status(0) == SC_TRACK_STOPPED)

        m.edits.normalize(0)
        m.settle()
        let after = try #require(m.core.copySample(track: 0))
        let peak = zip(after.left, after.right).map { max(abs($0), abs($1)) }.max() ?? 0

        #expect(approxEqual(peak, SampleEditor.normalizePeak, 1e-4))
        #expect(approxEqual(m.value(SC_P_START, track: 0), 0.1))
        #expect(approxEqual(m.value(SC_P_END, track: 0), 0.7))
        // A stopped track isn't started by the edit.
        #expect(m.status(0) == SC_TRACK_STOPPED)
    }

    @Test func normalizeLeavesSilenceAlone() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0)
        let before = try #require(m.core.copySample(track: 0))
        m.edits.normalize(0)
        m.settle()
        #expect(m.core.copySample(track: 0)?.left == before.left)
    }

    @Test func pasteCopiesTheSampleStoppedWithOpenCalipers() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        let source = try #require(m.core.copySample(track: 0))
        m.set(SC_P_START, 0.3, track: 2)
        m.set(SC_P_END, 0.4, track: 2)

        m.edits.copy(0)
        m.edits.paste(2)
        m.settle()

        #expect(m.core.copySample(track: 2)?.left == source.left)
        #expect(m.status(2) == SC_TRACK_STOPPED)
        #expect(m.value(SC_P_START, track: 2) == ParamSpec(SC_P_START).defaultValue)
        #expect(m.value(SC_P_END, track: 2) == ParamSpec(SC_P_END).defaultValue)
        #expect(m.selectedTrack == 2)
    }

    @Test func pasteOntoARecordingTrackEndsTheRecording() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        let source = try #require(m.core.copySample(track: 0))
        m.edits.copy(0)
        m.command(SC_CMD_RECORD, track: 1)
        m.render(seconds: 0.2)
        #expect(m.status(1) == SC_TRACK_RECORDING)

        m.edits.paste(1)
        m.render(seconds: 0.2)

        #expect(m.status(1) == SC_TRACK_STOPPED)
        #expect(m.core.copySample(track: 1)?.left == source.left)
    }

    @Test func pasteWithEmptyClipboardDoesNothing() {
        let m = AppModel.offline()
        m.edits.copy(0) // empty track: nothing copied
        #expect(m.edits.clipboard == nil)
        m.edits.paste(1)
        m.settle()
        #expect(m.status(1) == SC_TRACK_EMPTY)
    }

    @Test func clearEmptiesTheTrackAndResetsCalipers() {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.set(SC_P_START, 0.3, track: 0)
        m.set(SC_P_END, 0.6, track: 0)
        m.clearTrack(0)
        m.settle()
        #expect(m.status(0) == SC_TRACK_EMPTY)
        #expect(m.value(SC_P_START, track: 0) == ParamSpec(SC_P_START).defaultValue)
        #expect(m.value(SC_P_END, track: 0) == ParamSpec(SC_P_END).defaultValue)
    }

    // MARK: Undo

    @Test(arguments: ["Trim", "Reverse", "Normalize"])
    func undoPutsBackTheSampleAndCalipers(edit: String) throws {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.set(SC_P_START, 0.2, track: 0)
        m.set(SC_P_END, 0.7, track: 0)
        let before = try #require(m.core.copySample(track: 0))
        #expect(m.edits.undoableEdit(0) == nil)

        switch edit {
        case "Trim": m.edits.trim(0)
        case "Reverse": m.edits.reverse(0)
        default: m.edits.normalize(0)
        }
        m.settle()
        #expect(m.edits.undoableEdit(0) == edit)
        #expect(m.core.copySample(track: 0)?.left != before.left)

        m.edits.undo(0)
        m.settle()
        let after = try #require(m.core.copySample(track: 0))
        #expect(after.left == before.left)
        #expect(after.right == before.right)
        #expect(approxEqual(m.value(SC_P_START, track: 0), 0.2))
        #expect(approxEqual(m.value(SC_P_END, track: 0), 0.7))
        #expect(m.status(0) == SC_TRACK_PLAYING)
        #expect(m.edits.undoableEdit(0) == nil) // one step only
    }

    @Test func undoTakesBackOnlyTheLastEdit() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.set(SC_P_END, 0.5, track: 0)
        m.edits.trim(0)
        m.settle()
        let trimmed = try #require(m.core.copySample(track: 0))
        m.edits.normalize(0)
        m.settle()
        #expect(m.edits.undoableEdit(0) == "Normalize")
        m.edits.undo(0)
        m.settle()
        #expect(m.core.copySample(track: 0)?.left == trimmed.left)
    }

    @Test func undoPasteOverASample() throws {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.recordSine(track: 1, amp: 0.2)
        let original = try #require(m.core.copySample(track: 1))
        m.edits.copy(0)
        m.edits.paste(1)
        m.settle()
        #expect(m.edits.undoableEdit(1) == "Paste")
        m.edits.undo(1)
        m.settle()
        #expect(m.core.copySample(track: 1)?.left == original.left)
    }

    @Test func pasteOntoAnEmptyTrackHasNoUndo() {
        let m = AppModel.offline()
        m.recordSine(track: 0)
        m.edits.copy(0)
        m.edits.paste(1)
        m.settle()
        #expect(m.edits.undoableEdit(1) == nil)
    }

    @Test func clearingTheTrackDropsTheUndo() {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.edits.normalize(0)
        m.settle()
        #expect(m.edits.undoableEdit(0) != nil)
        m.clearTrack(0)
        m.settle()
        #expect(m.edits.undoableEdit(0) == nil)
    }

    @Test func recordingOverTheTrackDropsTheUndo() {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.edits.normalize(0)
        m.settle()
        m.command(SC_CMD_RECORD, track: 0) // playing: starts an overdub
        m.render(seconds: 0.1)
        #expect(m.edits.undoableEdit(0) == nil)
    }

    @Test func undoIsPerTrack() {
        let m = AppModel.offline()
        m.recordSine(track: 0, amp: 0.2)
        m.recordSine(track: 1, amp: 0.2)
        m.edits.normalize(0)
        m.settle()
        #expect(m.edits.undoableEdit(0) == "Normalize")
        #expect(m.edits.undoableEdit(1) == nil)
    }
}
