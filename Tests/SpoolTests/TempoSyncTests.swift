import Foundation
import SamplerCore
import Testing
@testable import Spool

/// A track's tempo grid against the clock: the badge's tempo and sync state, putting them back together, and the grid
/// riding along with the tape through edits and projects.
@MainActor
@Suite struct TempoSyncTests {
    /// Records one bar (4/4 at the current tempo) on the track: it then has a grid.
    private func recordBar(_ m: AppModel, track: Int = 0) {
        m.set(SC_P_REC_BARS, 2, track: track) // 1 bar
        m.command(SC_CMD_RECORD, track: track)
        m.render(seconds: 60 / Double(m.value(SC_G_TEMPO)) * 4 + 0.1)
    }

    @Test func aBarTakeIsLockedUntilTheTempoMoves() {
        let m = AppModel()
        #expect(m.trackSync(0) == nil) // empty
        recordBar(m)
        #expect(m.takeGrid(0) == TakeGrid(bpm: 120, meter: 2, beats: 4))
        #expect(m.trackTempoText(0) == "120")
        #expect(m.trackSync(0) == .locked)
        m.set(SC_G_TEMPO, 97)
        #expect(m.trackSync(0) == .offTempo)
        m.set(SC_G_TEMPO, 60) // half as fast: still in step
        #expect(m.trackSync(0) == .locked)
    }

    @Test func aFreeTakeHasNoBadge() {
        let m = AppModel()
        m.recordSine(track: 0)
        #expect(m.takeGrid(0) == nil && m.trackSync(0) == nil && m.trackTempoText(0) == nil)
    }

    @Test func speedChangesTheTracksTempo() {
        let m = AppModel()
        recordBar(m)
        m.set(SC_P_SPEED, 1.25, track: 0)
        #expect(m.trackTempoText(0) == "150")
        #expect(m.trackSync(0) == .offTempo)
        m.set(SC_P_SPEED, -2, track: 0) // backwards at double speed: in step
        #expect(m.trackSync(0) == .locked)
    }

    @Test func aMeterChangeLeavesItOffTheBars() {
        let m = AppModel()
        recordBar(m) // 4 quarters
        m.set(SC_G_METER, 1) // 3/4
        #expect(m.trackSync(0) == .offMeter)
        m.set(SC_G_METER, 0) // 2/4: two whole bars
        #expect(m.trackSync(0) == .locked)
    }

    @Test func setClockFromTrackTakesItsTempoAndMeter() {
        let m = AppModel()
        recordBar(m)
        m.set(SC_P_SPEED, 0.81, track: 0) // 97.2 BPM
        m.set(SC_G_METER, 8) // 6/8
        #expect(m.clockFromTrack(0)?.bpm == 97 && m.clockFromTrack(0)?.meter == 2)
        m.setClockFromTrack(0)
        #expect(m.value(SC_G_TEMPO) == 97 && m.value(SC_G_METER) == 2)
        #expect(m.trackSync(0) == .locked) // the speed took up the last 0.2 BPM
        #expect(abs(m.value(SC_P_SPEED, track: 0) - 97.0 / 120) < 1e-4)
    }

    @Test func setClockFromTrackFoldsIntoTheTempoRange() {
        let m = AppModel()
        recordBar(m)
        m.set(SC_P_SPEED, 2.5, track: 0) // 300 BPM: past TEMPO's 240
        m.setClockFromTrack(0)
        #expect(m.value(SC_G_TEMPO) == 150)
        #expect(m.trackSync(0) == .locked)
    }

    @Test func fitSpeedKeepsTheOctaveAndDirection() {
        let m = AppModel()
        recordBar(m)
        m.set(SC_G_TEMPO, 90)
        m.set(SC_P_SPEED, -1.4, track: 0) // nearer 1.5 than 0.75
        #expect(m.speedToFitClock(0) == -1.5)
        m.fitTrackToClock(0)
        #expect(m.trackSync(0) == .locked)
        m.set(SC_P_SPEED, 0.7, track: 0)
        #expect(m.speedToFitClock(0) == 0.75)
    }

    @Test func stretchPicksTheLeastStretchAndKeepsThePitch() {
        let m = AppModel()
        recordBar(m)
        m.set(SC_G_TEMPO, 150)
        m.set(SC_P_SPEED, -0.6, track: 0) // Speed to: nearest 0.6 → 0.625; Stretch to: nearest 1 → 1.25
        #expect(m.speedToFitClock(0) == -0.625)
        #expect(m.stretchToFitClock(0) == -1.25)
        m.stretchTrackToClock(0)
        #expect(m.value(SC_P_KEEP_PITCH, track: 0) == 1)
        #expect(m.trackSync(0) == .locked)
        m.setMode(SC_MODE_CHOP) // Chop doesn't keep pitch yet
        #expect(m.stretchToFitClock(0) == nil)
    }

    @Test func editsKeepTheGridOnlyWhileItIsWholeBeats() {
        let m = AppModel()
        recordBar(m)
        m.reverseSample(0)
        m.settle()
        #expect(m.takeGrid(0)?.beats == 4)
        m.set(SC_P_START, 0.5, track: 0) // the second half: two beats
        m.trimSample(0)
        m.settle()
        #expect(m.takeGrid(0)?.beats == 2)
        #expect(abs(Double(m.takeGrid(0)?.bpm ?? 0) - 120) < 0.1)
        m.undoSampleEdit(0)
        m.settle()
        #expect(m.takeGrid(0)?.beats == 4)
        m.set(SC_P_START, 0.3, track: 0) // 2.8 beats: off the grid
        m.trimSample(0)
        m.settle()
        #expect(m.takeGrid(0) == nil)
    }

    @Test func copyPasteCarriesTheGrid() {
        let m = AppModel()
        recordBar(m)
        m.copySample(0)
        m.pasteSample(1)
        m.settle()
        #expect(m.takeGrid(1) == m.takeGrid(0))
    }

    @Test func projectsKeepTheGrid() async throws {
        let store = ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("spool-projects-\(UUID().uuidString)", isDirectory: true))
        let a = AppModel(projectStore: store)
        recordBar(a)
        a.recordSine(track: 1)
        try await a.saveProject(name: "Grid", asNew: true)
        let b = AppModel(projectStore: store)
        try await b.loadProject(b.projects[0])
        for _ in 0..<10 { b.settle() }
        #expect(b.takeGrid(0) == TakeGrid(bpm: 120, meter: 2, beats: 4))
        #expect(b.takeGrid(1) == nil)
        #expect(!b.hasUnsavedChanges)
    }
}
