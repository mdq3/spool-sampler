# Code review findings

Reviewed 2026-12-18 at commit `abd6d9d`. Scope: the C++ core, the Swift model and audio layer, the SwiftUI views and
both test suites.

Tick an issue's box when its fix has landed. Line numbers are as of the commit above and will drift.

## How to read this

**Severity**

| Level | Meaning |
| --- | --- |
| High | Loses or corrupts the user's work, or is audibly wrong, in a situation a user is likely to reach |
| Medium | A real fault with a narrow trigger or a limited effect, or a gap that lets such faults through unnoticed |
| Low | Latent, cosmetic, or a maintainability cost with no effect on users today |

**Status of each finding**

- *Reproduced*: seen by running code.
- *Confirmed*: the code path was read end to end; not run.
- *Plausible*: follows from the code, but depends on framework or device behaviour that was not tested.

Only B1 was reproduced. The core test suite passed at the reviewed commit (252 tests); the app tests were not run.

## Summary

| Category | High | Medium | Low |
| --- | --- | --- | --- |
| Bugs: data integrity | 3 | 3 | 2 |
| Bugs: interaction | 0 | 2 | 3 |
| Audio thread and UI performance | 0 | 2 | 4 |
| Architecture | 0 | 2 | 3 |
| Duplication | 0 | 0 | 9 |
| Tests | 0 | 5 | 5 |
| Cleanup | 0 | 0 | 6 |

Suggested order: B2, B3, B4 (the three High bugs), then B1 and B5 (cheap, same area), then T1 so the fixes stay fixed.

---

## Bugs: data integrity

- [ ] **B1. A staged paste that survives a sample-rate change wipes the track** — Medium, reproduced
  - Where: `Engine::prepare` (`Engine.cpp:101-104`), the paste command (`Engine.cpp:197-199`).
  - Problem: `prepare` clears the staging buffers, sets `stageLen_ = 0` and clears `pasteBusy_`, but the queued
    `kCmdPaste` stays in the command queue. The next render swaps in an empty tape, clearing the track that
    `setSampleRate` had just restored.
  - Trigger: an output device with a different rate is connected between a paste being staged and the next render.
    A few milliseconds normally; about 130 ms during a project load; unbounded while audio is interrupted.
  - Fix: drop pending paste commands in `prepare` (or ignore a paste whose `stageLen_` is 0). Add a core test: paste,
    `sc_set_sample_rate`, render, expect the tape to be there.

- [ ] **B2. Clips held in Swift carry no sample rate** — High, confirmed
  - Where: `SampleClip` (`CoreEngine.swift:10`); used by `SampleEditor.clipboard`, its undo stack, and
    `pendingPastes` (`AppModel.swift:72`).
  - Problem: on a rate change the core resamples its own tapes, but these clips are pasted later at the old rate:
    wrong pitch and length (48 to 44.1 kHz: about 1.5 semitones sharp, 8% short).
  - Trigger: copy or edit a sample, connect a device that runs at another rate, then paste or undo. No timing needed.
  - Fix: store the rate on `SampleClip` and resample at paste time when it differs from `core.sampleRate`
    (`loadProject` already does this for files, `Project.swift:327`).

- [ ] **B3. Save can write the previous project's tapes into a just-loaded project** — High, confirmed
  - Where: `saveProject` (`Project.swift:303-306`), `loadProject` (`Project.swift:322-323`), `pumpPastes`
    (`Project.swift:533`).
  - Problem: save reads `hasSample` and the tapes from the core, but a load's tapes reach the core one per tick and
    `projectBusy` drops when `loadProject` returns, not when they land. Saving in between writes the new project's
    settings with the old project's audio, over the new project's folder.
  - Trigger: Save within about 130 ms of a load, or at any time after a load while audio is interrupted or failed.
  - Fix: keep `projectBusy` up until `pendingPastes.isEmpty && !core.pastePending`, or have save take pending clips
    in preference to the core's (as `hasUnsavedChanges` does, `Project.swift:359`).

- [ ] **B4. Loading a project or New Project can corrupt FILTER** — High, confirmed
  - Where: `apply` (`Project.swift:470-477`), `AppModel.set` (`AppModel.swift:123-136`).
  - Problem: `apply` sets params in enum order through `set`, which snaps `SC_P_FILTER` to a note using the track's
    current TYPE, KEY and ROOT. `SC_P_FILTER` comes before those three in the enum, so the saved value is snapped
    to the outgoing project's scale. If the incoming type is DJ nothing re-snaps it, and `markSaved` then records
    the wrong value as clean.
  - Trigger: the outgoing project has a track on the comb filter with KEY on; the incoming one differs.
  - Fix: write params in `apply` without snapping, or set TYPE, KEY and ROOT before FILTER. Add an app test.

- [ ] **B5. Deleting the open project leaves it marked as saved** — Medium, confirmed
  - Where: `deleteProject` (`Project.swift:346-350`).
  - Problem: `currentProject` is cleared but `savedState` is not, so `hasUnsavedChanges` stays false and New or Load
    discards the only remaining copy without the warning.
  - Fix: set `savedState = nil` (or to the empty project's state) when the deleted project is the open one.

- [ ] **B6. Sample edits fail silently while a paste is pending** — Medium, confirmed
  - Where: `SampleEditor.replace` (`SampleEditor.swift:135-137`) and its callers.
  - Problem: `replace` returns false when the core's paste slot is busy; trim, reverse, normalize and paste ignore
    the result. `paste()` has already sent STOP and changed the selected track by then (`SampleEditor.swift:37-41`).
  - Fix: queue the edit behind the pending paste, or check before changing any state and surface the failure.

- [ ] **B7. One unreadable track file makes the whole project unloadable** — Low, confirmed
  - Where: `ProjectStore.load` (`Project.swift:149-152`), `read` (`Project.swift:199`).
  - Problem: a missing or zero-length `trackN.caf` throws for the whole project, and the raw `AVAudioFile` error is
    shown instead of `ProjectError.audio`.
  - Fix: load the tracks that read, report the ones that did not, and wrap the error.

- [ ] **B8. `recordingBars` and `offeredChoices` read the selected track's settings for any track** — Low, plausible
  - Where: `AppModel+Transport.swift:10`, `AppModel+Params.swift:123`.
  - Problem: both take or imply a track but read `value(...)` with no track, which is the selected one.
  - Fix: pass the track through.

## Bugs: interaction

- [ ] **U1. A cancelled waveform touch never ends the scrub or the caliper drag** — Medium, plausible
  - Where: `WaveformView.swift:11-13`, `:261-270`.
  - Problem: `drag` and `touchStart` are `@State` cleared only in `onEnded`, which SwiftUI does not call for a
    cancelled gesture (a system gesture, the app going inactive). The tape head stays held, and the next tap moves a
    caliper instead of toggling play.
  - Fix: use `@GestureState` as `Knob.swift:19-21` and `Mixer.swift:221-223` do, and end the scrub when it resets.
    The tray swipe has the same shape (`PageTray.swift:95`, `nav.trayDrag`).

- [ ] **U2. Calipers are drawn at the modulated window but grabbed at the set values** — Medium, confirmed
  - Where: drawn at `WaveformView.swift:126-130`, hit-tested at `:245-248`.
  - Problem: with an LFO on START or END, touching the caliper where it is drawn can pick the other edge or the
    window.
  - Fix: hit-test against the positions that are drawn; keep dragging the set values.

- [ ] **U3. `ParamControl`'s `track:` is only partly honoured** — Low, confirmed (latent)
  - Where: `ParamControl.swift:33,43,45,61`; `ChoiceSelector.swift:140-141,159`.
  - Problem: `KeySelector`, `display` and `offeredChoices` always use the selected track. Harmless today, as explicit
    tracks are only passed for PAN, DRIVE and the sends.
  - Fix: pass the track through, with B8.

- [ ] **U4. FX reorder has no auto-scroll** — Low, confirmed
  - Where: `FXChain.swift:165-173`.
  - Problem: where the rail scrolls, a block cannot be dropped on a slot that is off screen.

- [ ] **U5. Latent trap in the scope trigger** — Low, confirmed (not reachable today)
  - Where: `TrackPads.swift:345`, `for i in 1...latest`.
  - Problem: traps if `scope.count == window`, which the guard at `:316` allows. `SC_SCOPE_SAMPLES` is 2048 so it
    does not fire.
  - Fix: `stride`, or guard `latest >= 1`.

## Audio thread and UI performance

- [ ] **P1. Click canceller FFT bursts on the audio thread** — Medium, confirmed in code; cost not measured
  - Where: `ClickCanceller::learn` and `startedOnClick` (`ClickCanceller.cpp:307-431`), `kN = 16384`
    (`ClickCanceller.hpp:115`).
  - Problem: when a click's window completes, one render does up to eight 16,384-point FFTs (two channels, learn and
    onset check). Allocation-free, but a spike in a 5 ms buffer.
  - Fix: measure the worst buffer on a device with the click on; if it shows, spread the work over later renders.

- [ ] **P2. Changing the click pitch rebuilds everything in one render** — Low, confirmed
  - Where: `Engine.cpp:361-362`, `Clock::build`, `ClickCanceller::retune`.
  - Problem: each step of the pitch control rebuilds three click waves and the canceller's weights and filters on
    the audio thread.

- [ ] **P3. Mixer `EQButton` recomputes its curve on every spectrum tick** — Medium, confirmed
  - Where: `Mixer.swift:156-157`.
  - Problem: the body reads `spectra.strips`, one observed array, so any track's spectrum change re-runs all four
    buttons, each rebuilding its param array and calling the core.
  - Fix: move the spectrum into a child view, as `PadScope` and `MasterLevelMeter` do.

- [ ] **P4. `EQGraph` redraws static content with the live spectrum** — Low, confirmed
  - Where: `EQPanel.swift:94,192`; `AppModel+EQ.swift:18`.
  - Problem: grid, labels and curves are redrawn every tick; if the invalidation reaches the body, `eqCurves()`
    (five core calls of 160 points) also runs per tick (not verified).
  - Fix: a separate Canvas layer for the spectrum.

- [ ] **P5. `WaveformView` does avoidable work per tick** — Low, confirmed
  - Where: `WaveformView.swift:70,78-84`.
  - Problem: 320 peak rects are filled one at a time and `BeatGrid` is rebuilt, though it depends only on length,
    tempo, meter and width.

- [ ] **P6. Main-thread file and resampling work** — Low, confirmed
  - Where: `ProjectStore.list` (`Project.swift:84-86`), `resampled` (`Project.swift:253`).
  - Problem: `list()` decodes every project and sizes every folder on the main actor, three times at launch.
    `resampled` runs there too, and is an unfiltered linear resample that aliases when downsampling. B2's fix will
    lean on it more.

## Architecture

- [ ] **A1. `Track` does too much** — Medium
  - Where: `Track.cpp` (1,557 lines), `Track::process` (`:1176-1555`, about 380 lines), `Track.hpp` (about 130
    members).
  - Problem: recording, transport, scrub, keep-pitch, overdub, chop, grain, modulation and telemetry share one class
    and one function. Each change risks the others, and none can be tested apart.
  - Fix: extract in the way `InsertChain` was. Candidates, most self-contained first: the keep-pitch ghost and
    stretcher, the scrubber, the recorder, the chop voices, the grain cloud. Group the telemetry atomics in a struct.

- [ ] **A2. `AppModel.set` hides domain logic** — Medium
  - Where: `AppModel.swift:123-136`.
  - Problem: the one write path for every param also snaps the filter, which is what makes B4 possible.
  - Fix: a plain write for restoring state, with snapping applied by the user-facing path only.

- [ ] **A3. `Project.swift` mixes four jobs** — Low
  - Where: `Project.swift` (558 lines): store, codec, migration and model glue. `apply` (`:456-503`) is 47 lines of
    transport, migration, mod destinations, FX order and pastes.
  - Fix: a codec type apart from `ProjectStore`; split `apply`.

- [ ] **A4. `AudioEngine` has no seam for testing** — Low
  - Where: `AudioEngine.swift`.
  - Problem: the interruption, route and background decisions are tied to the `AVAudioSession` singletons. The
    observers also mix `Task { @MainActor }` and `assumeIsolated` (`:204-229`), so handler order is not uniform.
  - Fix: see T6.

- [ ] **A5. The tick rate is implicit in three places** — Low
  - Where: the 33 ms sleep (`AppModel.swift:187`), `peakHeld = 30` (`CpuStats.swift:23`),
    `GrainLine.ticksPerSecond` (`WaveformLogic.swift:197`).
  - Fix: one constant.

## Duplication

All Low.

- [ ] **D1. Slew-toward-target idiom, 14 times in the core.**
  `x = target > x ? min(target, x + step) : max(target, x - step)`: nine in `Track.cpp`, three in `Effects.cpp`,
  one each in `Engine.cpp` and `InsertChain.cpp`. One helper in `DSP.hpp`.
- [ ] **D2. Stereo tape reads.** Paired `readHermite(bufL_…)` / `readHermite(bufR_…)` nine times in `Track.cpp`,
  each redoing the wrap and the coefficients. One stereo read.
- [ ] **D3. Head seating and the brake ramp.** `rewind`, `launch` and `seatHead` repeat the same three assignments
  (`Track.cpp:319-321,349-351,360-362`); `plannedTravel`, `restartStretch` and `process` each step the transport
  (`:707-714,766-774,1212-1219`).
- [ ] **D4. The effects' mix tail.** The "ramp rounding: really off" block is in six effects (`Effects.cpp:148,273,
  343,621`; `InsertChain.cpp:172,192`). A small mix-ramp type.
- [ ] **D5. Off/On switches are listed by hand.** A new switch needs its `set` line and an entry in a 20-term `if`
  (`Params.cpp:347-351`). A flag on `ParamDef` removes the second step. The 13 arrays of LFO names
  (`Params.cpp:136-151`) could be generated.
- [ ] **D6. Mod-destination lookup, four times.** `Page.swift:295,311`; `Project.swift:506,512`. Slot-name
  extraction repeats in `apply` (`Project.swift:480,486`); `AppModel+Params.swift:84` re-derives `Page.modSlot(of:)`.
- [ ] **D7. Tempo and status helpers.** `speedToFitClock` and `stretchToFitClock` differ in two values
  (`TempoSync.swift:132-142,153-162`); the meter maths repeats (`AppModel+Transport.swift:20-29`,
  `TempoSync.swift:26,82-83`); "recording or overdubbing" is spelled out in three files though
  `TrackStatus.isWriting` exists; `isAudible` re-implements the core's solo and mute rule
  (`AppModel+Params.swift:14`).
- [ ] **D8. Three tap detectors with different thresholds.** `TapOrDoubleTap.swift:10`, `CaliperGesture`
  (`WaveformLogic.swift:91-94`), and a hand-rolled one in `EQPanel.swift:298-305`.
- [ ] **D9. Repeated view code.**
  - `KeySelector` copies `ChoiceSelector`'s dropdown label (`ChoiceSelector.swift:174-190` vs `:106-126`).
  - The disabled look (opacity, hit testing, disabled) three times; cell height 62 declared five times.
  - `Knob` and `Fader` share drag and step code (`Knob.swift:71-87`, `Mixer.swift:247-263`).
  - EQ spectrum and log-x plotting in both `EQPanel.swift:112-126,183-191` and `Mixer.swift:147,165-177`.
  - The delete-sample alert verbatim (`TrackPads.swift:100-105`, `TransportBar.swift:96-101`); section title style,
    header pill and icon-over-title button each in two or three files.
  - Hard-coded radii, `Color.primary` and scattered "off" opacities where `Theme` has or should have a constant
    (`Segment.swift:12,25,37`; `FXChain.swift:132`; `WaveformView.swift:175`; `Knob.swift:50`).

## Tests

- [ ] **T1. Nothing runs the tests automatically** — Medium
  - No CI configuration in the repo. Add a workflow that runs `swift test` and the app tests.

- [ ] **T2. The performance assertions never run by default** — Medium
  - Where: `CpuLoadTests.swift:118-121`, `KeepPitchTests.swift:327-329`, both behind `#if !DEBUG`.
  - Fix: run `swift test -c release --filter CpuLoad` (and the keep-pitch one) as a step of T1.

- [ ] **T3. Nothing enforces the real-time rules** — Medium
  - Problem: no allocation hook or sanitizer on the render path, so the rules in `CLAUDE.md` hold by review only.
  - Fix: a test build that traps on `malloc` during `sc_render` / `sc_process_input`, or RealtimeSanitizer.

- [ ] **T4. ±5x speed has no test** — Medium
  - Problem: commit `abd6d9d` widened SPEED without tests. The highest explicit speed tested is 2
    (`KeepPitchTests.swift:198,273`).
  - Fix: pitch, keep-pitch, chop and window wrapping at |SPEED| of 5; the overdub fill in `writeTape` stops at 16
    cells (`Track.cpp:971`), worth a case too.

- [ ] **T5. No tests for the bugs above** — Medium
  - Add, with each fix: B1 (core), B2 to B6 (app). None of the load, save and rate-change sequences is covered.

- [ ] **T6. `AudioEngine`'s decisions are untested** — Low
  - Extractable as pure functions: the route-to-latency sum (`AudioEngine.swift:186-194`), the resume decision
    (`:141-149`), the interruption decision (`:174-181`), `finishTakes` (`:162-169`).

- [ ] **T7. Untested inputs** — Low
  - NaN and infinity through `sc_process_input`, `sc_set_param` and `sc_paste_sample` (the guards exist: `Params.cpp:226`,
    `Engine.cpp:462-463`). Input ring overflow and underrun (every harness pushes once per render). A NaN that
    reaches a delay, reverb or comb line would stay there: worth checking what the master guard leaves behind.

- [ ] **T8. Small coverage holes** — Low
  - Never set in a core test: `SC_P_GRAIN_PITCH`, `SC_G_DELAY_LEVEL`, `SC_P_EQ_B1_Q`, `SC_P_EQ_B3_Q`. The brake's
    ramp is not measured. Never called: `sc_echo_stats`, `sc_echo_path_profile`, `sc_echo_filter_updates`,
    `sc_effective_params`, `sc_master_peak`, `sc_meter_beats`, `sc_meter_unit`, `sc_rec_bars_count`.
  - The EQ graph's drag maths lives in the view and is untested (`EQPanel.swift:269-307`), while the tested
    `AppModel.eqStageDB` / `eqCurve` are not what the view uses (`EQPanel.swift:143-150`).

- [ ] **T9. Tests that cannot fail, or cannot stop** — Low
  - `InsertTests.swift:317` compares a call with itself (`amp: 0.3` is the default).
  - `EchoRoom.record` loops until recording starts, with no bound (`EchoCancelTests.swift:113`).
  - The command queue is tested twice with different tolerances (`CoreApiTests.swift:68-77`, `:349-357`).
  - Either/or assertions: `PageAndParamTests.swift:179,186-187`; `WaveformLogicTests.swift:256`.

- [ ] **T10. Test hygiene** — Low
  - `AppModel.offline()` defaults to the real project store (`Tests/SpoolTests/TestSupport.swift:13`): default to a
    temporary one.
  - Numbers where names exist: REC_BARS, LAUNCH, LFO shapes, click-stat slots (`QuantizeTests.swift:10,103`;
    `LaunchTests.swift:9,21`; `LfoTests.swift:227`; `ClickCancelTests.swift:211,231`).
  - Setup repeated despite helpers: `db`, `destIndex`, `choiceLabel`, "record arbitrary input" (about ten times),
    the JSON rewrite block in `ProjectTests` (four times).
  - 23 `print` calls in the core tests.

## Cleanup

All Low.

- [ ] **C1. Unused declarations.** `CoreEngine.eqResponse` (`CoreEngine.swift:153`), `CoreEngine.outputMuted`
  (`:130`), `ParamSpec.index` (`ParamSpec.swift:31`). `Page.title(mode:)` ignores its parameter (`Page.swift:16`).
- [ ] **C2. Misplaced comments.** `Track.hpp:105-107` (the input-latency comment sits on `launch`), `Track.hpp:144`
  (the pause comment sits on the take's meter), `CoreEngine.swift:152` (describes `scope`, sits on `eqResponse`),
  `Theme.swift:46` (`thumb` is documented as fader caps, used only by the switch). `HeaderBar.swift:32` says two
  alerts on one view do not work, while `ProjectsSheet.swift:106-138` hangs five on one: check which is right.
- [ ] **C3. Ring sizes rely on powers of two with no assert.** `SC_SCOPE_SAMPLES` and `SC_GRAIN_HISTORY` are indexed
  by a wrapping `uint32_t` modulo the size (`Api.cpp:242,338,353`; `Track.cpp:1155,1493,1524`). Add `static_assert`s.
  The envelope trigger's range is a literal 3 (`Params.cpp:165`) where the other choices use a count.
- [ ] **C4. No warning flags on the C++ target.** `Package.swift` sets none. Turn on `-Wall -Wextra` (and
  conversion warnings if tolerable) for the package's own sources.
- [ ] **C5. Magic numbers in the diagnostics.** Stats array sizes and positional `s[0]…s[11]`
  (`AudioEngine.swift:261-283`, `CoreEngine.swift:137-147`) with no shared constants in the header.
- [ ] **C6. Small oddities.** `ProjectData.currentVersion` has never been bumped (every migration is by key
  presence). `modDestParams` rebuilds a set on every call (`Project.swift:373`). `realtimeHandle` is a getter with a
  permanent side effect (`CoreEngine.swift:30-33`). Several types live in files named for something else (`Fader`
  in `Mixer.swift`, `TempoPad` in `HeaderBar.swift`, `PageControls` in `KnobGrid.swift`). "Too short to loop" is
  50 ms in `finishRecording` and 64 frames in `swapIn` (`Track.cpp:233,286`).

---

## What to keep as it is

Not issues; listed so the fixes above do not undo them.

- The layering: Swift sees only the C header; params are atomics, commands a single-producer queue, telemetry polled.
- Real-time discipline: everything preallocated, render blocks built in `nonisolated static` functions, the
  documented one-line patch to the vendored stretcher so it never allocates.
- Persistence: staged atomic saves, params by name and choices by label, `formerNames`, refusal of newer versions.
- Observation: `Cell` and `TrackTelemetry` assign only on change, and leaf views each read one fast-changing value.
- `WaveformLogic` as pure, tested rules apart from the view.
- Tests that measure audio (DFT ratios, dB against theory, frame-exact lengths, a simulated room for the
  cancellers) and structural tests that catch a forgotten step when adding a parameter.
