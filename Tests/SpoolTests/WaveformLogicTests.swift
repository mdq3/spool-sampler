import CoreGraphics
import SamplerCore
import Testing
@testable import Spool

private func state(_ mode: SCPlayMode = SC_MODE_LOOP, status: SCTrackStatus = SC_TRACK_PLAYING,
                   start: Float = 0.2, length: Float = 0.5, playhead: Float = 0.3) -> SCTrackState {
    var st = SCTrackState()
    st.status = status
    st.mode = mode
    st.loopStart = start
    st.loopLength = length
    st.playhead = playhead
    st.chopPlayhead = -1
    st.head2Playhead = -1
    st.grainCenter = 0.4
    st.numSlices = 4
    return st
}

private func overlay(_ st: SCTrackState, scrubMode: Bool = false, scrubbing: Bool = false,
                     spray: Float = 0) -> WaveformOverlay {
    WaveformOverlay(state: st, scrubMode: scrubMode, scrubbing: scrubbing, spray: spray)
}

/// What the waveform shows. The scrub and tray fixes were both about these rules.
@Suite struct WaveformOverlayTests {
    @Test(arguments: [SC_TRACK_EMPTY, SC_TRACK_RECORDING])
    func nothingOverlaidWithoutAFinishedLoop(status: SCTrackStatus) {
        let o = overlay(state(status: status), scrubMode: true, scrubbing: true)
        #expect(o.window == nil && o.marker == nil && o.tapeHead == nil && o.scrubGrip == nil)
        #expect(o.sliceLines.isEmpty && o.grainCenter == nil)
    }

    @Test func windowClipsAtTheEndOfTheRecording() {
        #expect(overlay(state(start: 0.2, length: 0.5)).window == 0.2...0.7)
        #expect(overlay(state(start: 0.8, length: 0.5)).window == 0.8...1)
    }

    @Test func loopShowsItsHeadAsTheMarker() {
        let o = overlay(state(playhead: 0.35))
        #expect(o.marker == 0.35 && !o.markerThick)
        #expect(o.tapeHead == nil) // the marker is the tape head
        #expect(o.scrubGrip == nil)
    }

    @Test(arguments: [SC_MODE_CHOP, SC_MODE_GRAIN])
    func tapeHeadHiddenInChopAndGrainUnlessHeld(mode: SCPlayMode) {
        // Scrub mode on but no finger down: no tape head (Fix tray behaviour / Fix scrub UI).
        #expect(overlay(state(mode), scrubMode: true).tapeHead == nil)
        #expect(overlay(state(mode)).tapeHead == nil)
        let held = overlay(state(mode, playhead: 0.6), scrubMode: true, scrubbing: true)
        #expect(held.tapeHead == 0.6)
        #expect(held.scrubGrip == 0.6)
    }

    @Test func scrubGripOnlyWhileHeld() {
        #expect(overlay(state(), scrubMode: true).scrubGrip == nil)
        let held = overlay(state(playhead: 0.25), scrubMode: true, scrubbing: true)
        #expect(held.scrubGrip == 0.25 && held.markerThick)
    }

    @Test func calipersLockInScrubMode() {
        #expect(overlay(state(), scrubMode: true).calipersLocked)
        #expect(!overlay(state()).calipersLocked)
    }

    @Test func chopShowsSlicesAndTheSoundingOne() {
        var st = state(SC_MODE_CHOP, start: 0.2, length: 0.4)
        st.currentSlice = 5 // wraps to slice 1 of 4
        st.chopPlayhead = 0.33
        let o = overlay(st)
        #expect(o.sliceLines.count == 4)
        #expect(zip(o.sliceLines, [0.2, 0.3, 0.4, 0.5]).allSatisfy { approxEqual($0, Float($1)) })
        let a = try! #require(o.activeSlice)
        #expect(approxEqual(a.lowerBound, 0.3) && approxEqual(a.upperBound, 0.4))
        #expect(o.marker == 0.33)
    }

    @Test func chopHidesMarkerBetweenGatedSlices() {
        let o = overlay(state(SC_MODE_CHOP))
        #expect(o.marker == nil && o.activeSlice == nil)
        #expect(o.sliceLines.count == 4)
    }

    @Test func chopSliceLinesWrapPastTheEnd() {
        let o = overlay(state(SC_MODE_CHOP, start: 0.8, length: 0.4))
        #expect(o.sliceLines.allSatisfy { (0..<1).contains($0) })
    }

    @Test func grainShowsSpawnPointNotTapeHead() {
        let o = overlay(state(SC_MODE_GRAIN), spray: 0.2)
        #expect(o.grainCenter == 0.4 && o.marker == nil && o.tapeHead == nil)
        #expect(o.sprayBands.count == 1)
        #expect(o.sliceLines.isEmpty)
    }

    @Test func head2ShowsWhenTheCoreReportsIt() {
        var st = state()
        st.head2Playhead = 0.55
        #expect(overlay(st).head2 == 0.55)
        #expect(overlay(state()).head2 == nil)
    }
}

@Suite struct SprayBandTests {
    @Test func noSprayNoBand() {
        #expect(WaveformOverlay.sprayBands(center: 0.5, spray: 0, loopStart: 0, loopLength: 1).isEmpty)
        #expect(WaveformOverlay.sprayBands(center: 0.5, spray: 0.3, loopStart: 0, loopLength: 0).isEmpty)
    }

    @Test func bandSitsAroundTheCentreInWindowTerms() {
        // Window 0.2...0.6, centre half way: 20% of the window either side is ±0.04.
        let b = WaveformOverlay.sprayBands(center: 0.4, spray: 0.2, loopStart: 0.2, loopLength: 0.4)
        #expect(b.count == 1)
        #expect(approxEqual(b[0].lowerBound, 0.36) && approxEqual(b[0].upperBound, 0.44))
    }

    @Test func bandWrapsInsideTheWindow() {
        // Centre near the window start: the band spills over to the window end.
        let b = WaveformOverlay.sprayBands(center: 0.21, spray: 0.2, loopStart: 0.2, loopLength: 0.4)
        #expect(b.count == 2)
        #expect(b.allSatisfy { $0.lowerBound >= 0.2 - 1e-6 && $0.upperBound <= 0.6 + 1e-6 })
        #expect(b.contains { approxEqual($0.upperBound, 0.6) })
        let total = b.map { $0.upperBound - $0.lowerBound }.reduce(0, +)
        #expect(approxEqual(total, 0.08))
    }

    @Test func sprayIsClamped() {
        let b = WaveformOverlay.sprayBands(center: 0.5, spray: 3, loopStart: 0, loopLength: 1)
        let total = b.map { $0.upperBound - $0.lowerBound }.reduce(0, +)
        #expect(approxEqual(total, 1))
    }
}

/// What a touch on the waveform grabs and does.
@Suite struct CaliperGestureTests {
    @Test func snapStepIsABeat() {
        // 2 s beats over an 8 s recording: a beat is a quarter of it.
        #expect(CaliperGesture.snapStep(on: false, lengthSeconds: 8, beatSeconds: 2) == nil)
        #expect(CaliperGesture.snapStep(on: true, lengthSeconds: 8, beatSeconds: 2) == 0.25)
        #expect(CaliperGesture.snapStep(on: true, lengthSeconds: 0, beatSeconds: 2) == nil)
    }

    @Test func snappedEdgesLandOnGridLines() {
        #expect(CaliperGesture.drag(.start, began: (0, 1), current: (0, 1), x: 0.33, dx: 0.33, snap: 0.25) == (0.25, 1))
        #expect(CaliperGesture.drag(.end, began: (0, 1), current: (0, 1), x: 0.4, dx: -0.6, snap: 0.25) == (0, 0.5))
        // A grid that doesn't divide the recording: its end is a snap point too.
        #expect(CaliperGesture.drag(.end, began: (0, 0.6), current: (0, 0.6), x: 0.98, dx: 0.38, snap: 0.3) == (0, 1))
        #expect(CaliperGesture.snapped(0.5, step: nil) == 0.5)
    }

    @Test func snappedEdgesKeepAGridStepApart() {
        let s = CaliperGesture.drag(.start, began: (0, 0.5), current: (0, 0.5), x: 0.6, dx: 0.6, snap: 0.25)
        #expect(s == (0.25, 0.5))
        let e = CaliperGesture.drag(.end, began: (0.5, 1), current: (0.5, 1), x: 0.4, dx: -0.6, snap: 0.25)
        #expect(e == (0.5, 0.75))
    }

    @Test func snappedWindowKeepsItsLength() {
        let m = CaliperGesture.drag(.window, began: (0.25, 0.5), current: (0.25, 0.5), x: 0.5, dx: 0.3, snap: 0.25)
        #expect(m == (0.5, 0.75))
    }

    let w: CGFloat = 400 // 28pt grab radius = 0.07 of the width

    @Test func grabsTheNearbyCaliper() {
        #expect(CaliperGesture.pickTarget(at: 0.22 * w, width: w, start: 0.2, end: 0.7) == .start)
        #expect(CaliperGesture.pickTarget(at: 0.68 * w, width: w, start: 0.2, end: 0.7) == .end)
        #expect(CaliperGesture.pickTarget(at: 0.15 * w, width: w, start: 0.2, end: 0.7) == .start)
    }

    @Test func insideTheWindowMovesIt() {
        #expect(CaliperGesture.pickTarget(at: 0.45 * w, width: w, start: 0.2, end: 0.7) == .window)
    }

    @Test func outsideTheWindowGrabsTheNearerEdge() {
        #expect(CaliperGesture.pickTarget(at: 0.02 * w, width: w, start: 0.2, end: 0.7) == .start)
        #expect(CaliperGesture.pickTarget(at: 0.95 * w, width: w, start: 0.2, end: 0.7) == .end)
    }

    @Test func stackedCalipersPickBySide() {
        #expect(CaliperGesture.pickTarget(at: 0.48 * w, width: w, start: 0.5, end: 0.5) == .start)
        #expect(CaliperGesture.pickTarget(at: 0.52 * w, width: w, start: 0.5, end: 0.5) == .end)
    }

    @Test func calipersNeverCrossOrCollapse() {
        let s = CaliperGesture.drag(.start, began: (0.2, 0.7), current: (0.2, 0.7), x: 0.9, dx: 0.7)
        #expect(approxEqual(s.start, 0.7 - CaliperGesture.minGap) && s.end == 0.7)
        let e = CaliperGesture.drag(.end, began: (0.2, 0.7), current: (0.2, 0.7), x: 0.05, dx: -0.65)
        #expect(e.start == 0.2 && approxEqual(e.end, 0.2 + CaliperGesture.minGap))
    }

    @Test func edgeDragFollowsTheFingerWithinBounds() {
        #expect(CaliperGesture.drag(.start, began: (0.2, 0.7), current: (0.2, 0.7), x: -0.3, dx: -0.5) == (0, 0.7))
        #expect(CaliperGesture.drag(.end, began: (0.2, 0.7), current: (0.2, 0.7), x: 1.4, dx: 0.7) == (0.2, 1))
        #expect(CaliperGesture.drag(.end, began: (0.2, 0.7), current: (0.2, 0.7), x: 0.8, dx: 0.1) == (0.2, 0.8))
    }

    @Test func windowDragKeepsLengthAndStaysInside() {
        let mid = CaliperGesture.drag(.window, began: (0.2, 0.5), current: (0.25, 0.55), x: 0.5, dx: 0.1)
        #expect(approxEqual(mid.start, 0.3) && approxEqual(mid.end, 0.6))
        let right = CaliperGesture.drag(.window, began: (0.2, 0.5), current: (0.2, 0.5), x: 1, dx: 0.9)
        #expect(approxEqual(right.start, 0.7) && approxEqual(right.end, 1))
        let left = CaliperGesture.drag(.window, began: (0.2, 0.5), current: (0.2, 0.5), x: 0, dx: -0.9)
        #expect(left.start == 0 && approxEqual(left.end, 0.3))
    }

    @Test func scrubModeTouchesGrabTheTape() {
        #expect(CaliperGesture.scrubs(holdingTape: false, dragging: false, scrubMode: true))
        #expect(!CaliperGesture.scrubs(holdingTape: false, dragging: false, scrubMode: false))
        // A caliper drag started before SCRUB was switched on keeps going.
        #expect(!CaliperGesture.scrubs(holdingTape: false, dragging: true, scrubMode: true))
        // A touch holding the tape keeps it, even if SCRUB went off meanwhile.
        #expect(CaliperGesture.scrubs(holdingTape: true, dragging: false, scrubMode: false))
    }

    @Test func tapTogglesPlayOnlyWhenStillAndUnheld() {
        func tap(dragged: Bool = false, moved: CGFloat = 0, duration: Double = 0.1,
                 scrubMode: Bool = false, heldTape: Bool = false, enabled: Bool = true) -> Bool {
            CaliperGesture.isTap(enabled: enabled, dragged: dragged, moved: moved, duration: duration,
                                 scrubMode: scrubMode, heldTape: heldTape)
        }
        #expect(tap())
        #expect(tap(duration: 2)) // a slow still tap is still a tap outside scrub mode
        #expect(!tap(dragged: true))
        #expect(!tap(moved: CaliperGesture.tapSlop))
        #expect(!tap(enabled: false))
        // Scrub mode: quick is a tap, a long still touch was holding the tape.
        #expect(tap(scrubMode: true, heldTape: true))
        #expect(!tap(duration: 0.5, scrubMode: true, heldTape: true))
        // Outside scrub mode, a touch that held the tape (SCRUB switched off mid-touch) is no tap.
        #expect(!tap(heldTape: true))
    }
}

@Suite struct BeatGridTests {
    @Test func twoBarsOfFourFour() {
        // 120 BPM, 4/4: 0.5 s beats, 2 bars = 4 s.
        let g = BeatGrid(lengthSeconds: 4, beatSeconds: 0.5, beatsPerBar: 4, width: 400)
        #expect(g.bars == [0.5])
        #expect(g.beats == [0.125, 0.25, 0.375, 0.625, 0.75, 0.875])
    }

    @Test func denseGridDropsBeatsThenThinsBars() {
        // 64 bars in 400 pt: beats 1.6 pt apart (hidden), bars 6.25 pt (all kept).
        let g = BeatGrid(lengthSeconds: 128, beatSeconds: 0.5, beatsPerBar: 4, width: 400)
        #expect(g.beats.isEmpty)
        #expect(g.bars.count == 63)
        // 256 bars: bars 1.56 pt apart, every 4th kept.
        let d = BeatGrid(lengthSeconds: 512, beatSeconds: 0.5, beatsPerBar: 4, width: 400)
        #expect(d.bars.count == 63)
    }

    @Test func emptyOrStopped() {
        #expect(BeatGrid(lengthSeconds: 0, beatSeconds: 0.5, beatsPerBar: 4, width: 400) == BeatGrid(lengthSeconds: 0, beatSeconds: 0, beatsPerBar: 0, width: 0))
    }
}

@Suite struct WaveformAccessibilityTests {
    private func status(_ s: SCTrackStatus, countIn: Int32 = 0, paused: Bool = false) -> TrackStatus {
        var st = SCTrackState()
        st.status = s
        st.countIn = countIn
        st.paused = paused ? 1 : 0
        return TrackStatus(st)
    }

    @Test func summaryReadsWhatTheTrackHoldsAndDoes() {
        let empty = WaveformAccessibility.summary(status(SC_TRACK_EMPTY), lengthSeconds: 0, start: 0, end: 1, playhead: 0, bars: nil)
        #expect(empty == "Empty")
        let countIn = WaveformAccessibility.summary(status(SC_TRACK_EMPTY, countIn: 3), lengthSeconds: 0, start: 0, end: 1,
                                                    playhead: 0, bars: nil)
        #expect(countIn == "Counting in, 3")
        #expect(WaveformAccessibility.summary(status(SC_TRACK_RECORDING), lengthSeconds: 2.44, start: 0, end: 1, playhead: 0,
                                              bars: nil) == "Recording, 2.4 seconds")
        #expect(WaveformAccessibility.summary(status(SC_TRACK_RECORDING), lengthSeconds: 2.44, start: 0, end: 1, playhead: 0,
                                              bars: "BAR 2/4") == "Recording, bar 2/4")
        // The whole recording loops: no window to read out.
        #expect(WaveformAccessibility.summary(status(SC_TRACK_PLAYING), lengthSeconds: 4, start: 0, end: 1, playhead: 0.5,
                                              bars: nil) == "Playing, 4.0 seconds, head at 2.0 seconds")
        // A window (calipers crossed read in order), paused.
        #expect(WaveformAccessibility.summary(status(SC_TRACK_STOPPED, paused: true), lengthSeconds: 4, start: 0.75, end: 0.25,
                                              playhead: 0.25, bars: nil)
                == "Paused, 4.0 seconds, loop 1.0 to 3.0 seconds, head at 1.0 second")
        #expect(WaveformAccessibility.summary(status(SC_TRACK_STOPPED), lengthSeconds: 4, start: 0, end: 1, playhead: 0,
                                              bars: nil).hasPrefix("Stopped"))
    }

    @Test func nudgeMovesAnEdgeAFreeStep() {
        let up = WaveformAccessibility.nudge(.start, up: true, start: 0.2, end: 0.8, snap: nil)
        #expect(abs(up.start - 0.22) < 1e-6 && up.end == 0.8)
        let down = WaveformAccessibility.nudge(.end, up: false, start: 0.2, end: 0.8, snap: nil)
        #expect(down.start == 0.2 && abs(down.end - 0.78) < 1e-6)
        // Held inside the recording and apart from the other edge.
        #expect(WaveformAccessibility.nudge(.start, up: false, start: 0.01, end: 0.8, snap: nil).start == 0)
        #expect(WaveformAccessibility.nudge(.end, up: true, start: 0.2, end: 0.99, snap: nil).end == 1)
        let squeezed = WaveformAccessibility.nudge(.start, up: true, start: 0.5, end: 0.51, snap: nil)
        #expect(abs(squeezed.start - (0.51 - CaliperGesture.minGap)) < 1e-6)
    }

    @Test func nudgeWithSnapStepsBeatLineToBeatLine() {
        let step: Float = 0.125
        // On a line: a whole step. Between lines: to the next one that way.
        #expect(WaveformAccessibility.nudge(.start, up: true, start: 0.25, end: 1, snap: step).start == 0.375)
        #expect(WaveformAccessibility.nudge(.start, up: true, start: 0.3, end: 1, snap: step).start == 0.375)
        #expect(WaveformAccessibility.nudge(.start, up: false, start: 0.3, end: 1, snap: step).start == 0.25)
        #expect(WaveformAccessibility.nudge(.end, up: false, start: 0, end: 1, snap: step).end == 0.875)
        // A grid that doesn't divide the recording: the end of the recording is the last line.
        #expect(WaveformAccessibility.nudge(.end, up: true, start: 0, end: 0.9, snap: 0.3).end == 1)
    }
}
