# Spool — iOS tape sampler

Spool (working name) is an iOS sampler built around **real-time audio capture, tape-style
looping, granular synthesis and deep modulation**. There is deliberately **no step sequencer**:
rhythm comes from chopping loops into slices that are triggered as the tape head crosses them, and from
LFOs (synced to the tape loop) that pulse levels, filters, positions, etc. The workflow: a few
tracks, each a fixed chain of "devices" you page through with a grid of knobs, with modulation assignable to almost any parameter.

See `docs/ROADMAP.md` for the plan and what is done.

## Repository layout

```
project.yml                      XcodeGen spec (the .xcodeproj is generated, not committed)
App/                             SwiftUI app: target "Spool" (iOS) and "SpoolMac" (macOS), the same sources
  SpoolWindow.swift              the window scene, shared; each platform's @main builds on it:
  iOS/SpoolApp.swift             iOS target only (+ ProjectCommands: File items that open the projects sheet)
  Mac/SpoolApp.swift             macOS target only (+ Settings, About windows; AppDelegate owns the model and asks
                                 to save before quitting; ProjectFiles + FileCommands: the File menu, Save / Open
                                 dialogs, Open Recent, .spool from Finder; MacCommands: About)
  Audio/CoreEngine.swift         Swift wrapper over the C API (main thread side); the audio host's `AudioHostCore`
  Model/AppModel.swift           @Observable UI state; mirrors params, polls telemetry at ~30 Hz
  Model/AppModel+*.swift         its param helpers, transport, EQ curves (Project.swift: save / load;
                                 ICloudProjects.swift: the projects folder in iCloud Drive, sync, conflicts)
  Model/Navigation.swift …       its parts: Navigation (tray, page), SampleEditor, CpuStats, TrackTelemetry
  Model/ParamSpec.swift          param metadata (read from the core) + display formatting
  Model/Page.swift               which params appear on each device page
  UI/                            views: track pads, waveform, transport, knob grid
  Mac/                           macOS target only: entry point, Settings window, About + Acknowledgements windows,
                                 Info.plist, entitlements
Packages/SamplerCore/            Swift package with the C++ DSP core
  Sources/SamplerCore/include/sampler_core.h   THE public C API (only thing Swift sees)
  Sources/SamplerCore/*.cpp/.hpp               DSP implementation (C++20)
  Tests/SamplerCoreTests/        Swift Testing tests that drive the core offline (Harness etc. in TestSupport.swift)
Packages/SpoolPlatform/          everything that differs between iOS and macOS (the app's own sources: no UIKit / AppKit,
                                 no #if os); per-platform files in iOS/ and macOS/ folders, inside #if os(...)
  Sources/AudioHost/             AudioEngine (public facade: status, mic permission) over a platform Driver:
                                 iOS/SessionDriver (AVAudioSession + AVAudioEngine: sink node -> core -> source node),
                                 macOS/HALDriver (one AUHAL unit, full duplex, on the default devices; two devices are
                                 joined in a private aggregate; AVAudioEngine can't, docs/MACOS.md), macOS/AudioDevices
                                 (HAL calls), macOS/DevicePlan (pure decisions, tested), macOS/AudioDeviceSettings
                                 (device / buffer choices, `AudioEngine.devices`); RealtimeIO: the cycle's C calls
  Sources/PlatformUI/            SwiftUI shims: Color(light:dark:), Image.template, .tapOrDoubleTap, .holdDrag,
                                 .contextMenuPreviewShape, .customMenuLabel, .inlineNavigationTitle, .desktopWindowMinSize,
                                 CornerInsetReader, SystemSettings, AppActivity, .onScrollWheel, PointerModifiers,
                                 .onPlainKey (single-key commands, AppModel.handleKey), .sheetCloseButton,
                                 .pointerCursor (Mac cursors, fixed or by position), SettingsButton (Mac only),
                                 MainScene (the one window: a Window on the Mac), FileAccess (bookmarks),
                                 .closingQuitsApp (Mac: closing the window quits, App/Mac/AppDelegate asks to save)
  Tests/AudioHostTests/          DevicePlan, AudioDeviceSettings tests (swift test, macOS)
Tests/SpoolTests/                app unit tests (AppModel, pages, param formatting)
docs/ROADMAP.md                  phased plan
docs/MACOS.md                    the macOS port: spike results, structure, phases
```

## Build & test

```bash
xcodegen generate                       # regenerate Spool.xcodeproj after adding/removing files
cd Packages/SamplerCore && swift test   # fast DSP tests on macOS, no simulator needed
cd Packages/SpoolPlatform && swift test   # the platform package on macOS (its iOS halves build via xcodebuild)
cd Packages/SamplerCore && swift test -c release --filter CpuLoad   # "everything on" render benchmark (prints x real time)
xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild test -project Spool.xcodeproj -scheme Spool -destination 'platform=iOS Simulator,name=iPhone 17'  # app tests
xcodebuild test -project Spool.xcodeproj -scheme SpoolMac -destination 'platform=macOS'   # the same app tests on the Mac
```

Both apps carry the iCloud entitlement (container `iCloud.com.mdq3.spool`), so builds for a device or the Mac
need signing: add `-allowProvisioningUpdates` to xcodebuild (and `-allowProvisioningDeviceRegistration` for a
new device). Simulator builds don't.

Always run `swift test` after touching the core, and build the app after touching the C header
or Swift code; run the app tests (`Tests/SpoolTests`, Swift Testing, hosted by the app) after
touching `App/Model`. They drive a real `AppModel` offline (its audio engine is never started
under tests): `render(seconds:)` in `TestSupport.swift` feeds and renders the core, then calls `tick()`. New Swift/C++ files under `App/` or the package are picked up automatically, but
the Xcode project must be regenerated (`xcodegen generate`) for new files in `App/`.

## Architecture

**Threads.** Main thread (SwiftUI) ↔ C API ↔ audio render thread.
- Parameters: `std::atomic<float>` per track/global param. UI writes with `sc_set_param`,
  the audio thread reads them once per 32-frame control block.
- Commands (record/play/clear/retrigger): lock-free SPSC queue, drained at the start of each render.
  The main thread is the **only** producer — call `sc_send_command` from the main actor only.
- Telemetry (status, playhead, peaks, LFO values, effective modulated values, grain spawns):
  atomics written by the audio thread, polled by `AppModel.tick()`. That includes the header's CPU meter
  (`sc_cpu_load`: `Engine::render` times itself against the buffer's duration; the source node passes each buffer's
  sample time to `sc_note_render_time`, which counts skipped buffers as dropouts).
- Input: each I/O cycle hands the mic's frames to a lock-free ring (`sc_process_input`) and then renders
  (`sc_render`), both through `RealtimeIO` (AudioHost); on iOS from an `AVAudioSinkNode` and an `AVAudioSourceNode`.

**Signal flow per track:** tape head (speed/brake, always running) → source (Loop | Chop |
Grain, all reading the same loop buffer and following the tape speed) →
insert fx, a reorderable chain (`InsertChain`, `SC_P_FX_ORDER`; default bitcrush → ringmod → pitch → phaser → chorus → distortion → filter → comp); the distortion (`Distortion` in `Effects`: soft / hard clip, sine and triangle folders, rectifier, with BIAS; run at twice the rate with ADAA, its dry signal always delayed `kLatency` samples to match; tune against `DistortionTests`); the filter (DJ type: LP⇄HP + resonance; comb type: tuned feedback comb, KEY snaps it to a scale on ROOT; formant type: three band passes, FILTER morphs U → O → A → E → I, SIZE moves them together, tune against `FormantFilterTests`); the compressor (`Compressor` in `Effects`, soft knee; its KEY: its own input, the clock crossing a NOTE (a 0 dBFS hit, so THRESH sets the duck's depth: pumping), or another track's output peak from `Engine::keyLevels_`, a block late if that track renders after it; tune against `CompressorTests`) → EQ (`Eq`: resonant high pass, three bands — bell, or shelf on the outer two — and resonant low pass, the passes 12 or 24 dB/oct; fixed, not in the reorderable chain; edited on the EQ panel from each mixer strip, with its curves (whole and per stage) from `sc_eq_curve` over a live spectrum of `sc_eq_scope`) → level/pan → dry bus + delay send + reverb send.
Master: dry + ping-pong tape delay + FDN reverb (with shimmer feedback) + input monitor →
soft limiter. The "resample" record source is the master mix before the master volume, with
the default track level made up (so resampling at default levels keeps loudness).

**Keep pitch.** `SC_P_KEEP_PITCH` makes SPEED change the timing only. In Grain mode the grains just leave SPEED out of
their read rate. In Chop mode each slice still fires as the head crosses it but plays at its own pitch: cut short by
the next slice when faster, fading out to stop at its own slice's end (a gap) when slower (`renderChop`). In Loop mode `TapeStretch` (two Signalsmith Stretch instances, vendored header-only in
`ThirdParty/`, see its README) pitch-corrects a second read of the tape, the ghost: `lookahead()` frames (100 ms)
ahead along the head's planned path (window wraps, BOUNCE, BRAKE's ramp), so the corrected sound comes out in step
with the head; the head itself (overdubs, LFOs, playhead) is untouched. Jumps of the path (retrigger, launch, PLAY /
STOP, a SPEED set at once…) restart the stretcher from a pre-rolled read (`outputSeek`, a burst of FFTs; at most
`Engine::kStretchRestarts` a render, the rest wait a render). BRAKE, scrubbing and wow/flutter still bend the pitch.
Overdubs (any mode, mic or resample) go through a second `TapeStretch`, `dubShift_`, pitching the input up by |SPEED|
so the tape holds it as if recorded at 1x; its fade is applied before the shift and it is written `lookahead()` plus
the input's round trip behind the head, at the head's recorded position then (`posHist_`). Tune against `KeepPitchTests`.
Third-party licences are shown in iOS Settings (`App/Resources/Settings.bundle/Acknowledgements.plist`) and, on the
Mac, in the Acknowledgements window (About Spool → Acknowledgements…), copied from that plist by a build script.

**Mic input on the speaker.** While the output is the built-in speaker (`sc_set_mute_on_mic_overdub`), the mic
first goes through `EchoCanceller` (switch `SC_G_REC_ECHO_CANCEL`): a two-filter frequency-domain adaptive filter that
learns the speaker-to-mic path from the engine's own output and subtracts it (no gating; adds 64 frames of latency;
the output is mono while it runs). It stops learning while something is played into the mic, judged by the coherence
of the mic with its echo estimate, and starts over only when cancelling keeps making the mic louder. The output is
ducked by `SC_G_REC_DUCK` while a track records from the mic (switch `SC_G_REC_DUCK_ON`). Tune it against
`EchoCancelTests` (a simulated speaker, room and player).
The metronome click (`Clock`, ducked with the loops) is handled apart by `ClickCanceller`, on the same switch: one echo
template per click accent, learnt from the clicks (the engine knows each one's waveform and start frame; the ping is
made spectrally narrow, and its band and its overtones' are learnt). It subtracts the click's echo before
`EchoCanceller`, whose reference leaves the click out, learns from what is left after it, and tells it not to learn
while a click it can't yet cancel well is coming back; it doesn't learn from a click that something played started on (still there at the end of the click's window, past the echo its template expects). The click's pitch (SC_G_CLICK_PITCH) can change while it runs:
`ClickCanceller::retune` rebuilds what follows from it on the audio thread and starts the templates over. Keep the click a
smooth, tonal ping (no noise or sharp attacks): the canceller depends on its narrow band. Then it suppresses the residue: narrow cuts at the click's pitch
and overtones while its echo comes back, only as deep as the expected residue makes up what is in the band (a note
played there masks it and is left alone). Tune it against `ClickCancelTests` (they read `sc_click_cancel_stats`).

**Tape head model.** Each track has one tape head (`pos_`) moving at
`speed × transport (brake)` inside a circular loop window (`START`, `LENGTH`, both
fractions of the recording; the window can wrap past the end). Its normalized phase in the window
(`tapePhase_`) + a loop counter is the time base for everything rhythmic: chop slice triggers and synced
LFOs are locked to the tape, so slowing the tape slows the rhythm. Jumps are crossfaded.

**Clock and bars.** `Clock` (in `Engine`) is the shared tempo clock: beats are whole frames, so a bar is too. It
runs while anything plays or records (or always with the click On). With the click on, RECORD arms a track for a bar of count-in (`Engine::armLeft_`)
and it starts writing on a downbeat; each track's SC_P_REC_BARS makes new loops whole bars, ending frame-exact
(`Track::finishTake` / `recordUntil`), so they stay on the clock. Its SC_P_LAUNCH cues PLAY / RETRIGGER
(`Engine::cued_`) to the next beat or bar (`Track::launch`). Live-input takes and overdubs are shifted back by the
round trip (`sc_set_io_latency`, set by the audio host's driver from the route, plus the echo canceller's block).
Grain DENSITY and delay TIME each have a SYNC (Free / Tempo): on Tempo a second param, a note value (`SC_UNIT_NOTE`,
`sc_note_quarters`), takes the knob's place (`AppModel.shownParam`). Synced grains spawn as the clock crosses each note
(`Clock::blockQuarters`, handed to tracks by `Track::setClock`); an LFO on DENSITY moves the note value then.

**Modulation.** 4 LFOs per track (`SC_P_MODn_*`). Destination is an index into the list of
modulatable params (`sc_mod_dest_param`); another slot's settings are offered only as its type uses them
(`Page.modDestFields(type:)`: an LFO's RATE / DEPTH, an envelope's DEPTH, a sequence's DEPTH / GLIDE). Modulation is applied in *normalized* space at control
rate (every 32 frames); `sc_effective_param` returns the post-modulation value for UI rings.
A slot can instead be an envelope (`SC_MOD_TYPE`, `Envelope` in `Track.hpp`): ATTACK / DECAY, a bipolar
`SC_MOD_ENV_DEPTH`, fired (`SCEnvTrigger`, checked per block in `Track::updateParams`) by the track's level (a peak
follower on the source before the inserts, `envLevel_`), each slice (Chop: the slices that play, `sliceFired_`), the
clock crossing a note value, the loop wrap, or the input (`inputLevel_`: the same follower on what the track would record,
the mic or the mix by `SC_P_REC_SOURCE`, recording or not). The UI offers Slice only in Chop mode (`AppModel.offeredChoices`).
On Level or Input, `SC_MOD_RESPONSE` (RESPOND TO: Threshold / Loudness) can make it follow the loudness instead of firing
(`LoudnessFollower` in `Track.hpp`): its value is how far the level is above THRESH, over 24 dB, smoothed by ATTACK and
DECAY (captioned RELEASE then, `AppModel.caption`). Tune against `LoudnessModTests`.
The LFO page swaps the slot's controls by type (`Page.modParams`); the waveform draws each Level envelope's THRESH
(`EnvThreshold`, on the peaks' √amplitude scale).
Tune against `EnvelopeModTests`.
A slot can also be a sequence (`SC_MOD_TYPE_SEQ`, `StepSeq` in `Track.hpp`): `SC_SEQ_STEPS` (8) values
(`SC_MOD_STEP1…`, not destinations), scaled by the LFO's DEPTH and glided over GLIDE. Its own TRIGGER
(`SC_MOD_SEQ_TRIGGER`, Loop by default; an envelope's starts on Level) picks the step rather than firing it: Loop spreads
the steps over the tape phase, Slice takes the playing slice's index (Chop: `sliceOut`),
Clock counts notes from bar 0, Level and Input step on per hit (back to the first on PLAY / retrigger, `seqRestart_`). The step
playing is `SCTrackState.modSteps`. Its page is `SequenceControls`, all in the half tray (the tray's height only ever depends on the page): TYPE,
TRIGGER, DEST and ON as the usual row, then the steps on `StepEditor` (a drag edits the one
bar it starts on; a line through the bars draws the glided output, against `AppModel.seqStepSeconds`,
each slide centred between its bars: half a GLIDE early) with DEPTH, GLIDE and what the trigger listens to in a column of knobs beside them; aimed at a semitone param it snaps to whole semitones of DEPTH's reach
(`AppModel.seqSemitone`). Tune against `SequenceModTests`.

## Real-time rules (audio thread code in the core)

The code reachable from `sc_render` / `sc_process_input` must never:
allocate or free memory, lock a mutex, call Objective-C/Swift runtime, log/print, or do file I/O.
All buffers are preallocated in `prepare()`. Keep per-sample work cheap; put coefficient math in
the per-block section. In Swift, render blocks are built in `nonisolated static` functions so they
are never main-actor isolated, and only call C functions (`RealtimeIO`) with a captured `RealtimeHandle`.

`sc_set_sample_rate` reallocates and must only be called while audio is stopped.

## Adding a parameter (checklist)

Core (`Packages/SamplerCore/Sources/SamplerCore/`):
1. Add an enum value in `sampler_core.h` (`SC_P_*` for per-track, before `SC_TRACK_PARAM_COUNT`;
   `SC_G_*` for global, before `SC_PARAM_COUNT`).
2. Describe it in `Params.cpp` (name, short name, range, default, unit, modulatable, discrete, curve). Marked
   modulatable, it becomes an LFO destination by itself.
3. A choice (`SC_UNIT_CHOICE`): its labels in `choiceLabel` (`Params.cpp`). With more than two options, or two that
   aren't Off/On, give its values names in `sampler_core.h` (`typedef enum { …, SC_X_COUNT }`, like `SCClickMode`),
   take its range from the count, add the labels' size to the `static_assert` there, and compare names, not
   numbers. An Off/On switch: add it to the `offOn` list in `choiceLabel` (the app draws a switch for exactly 0…1
   labelled Off / On).
4. Use it in `Track.cpp` / `Engine.cpp` (an insert's: `InsertChain.cpp`) via `eff_[...]` (modulated) or `base_[...]`.
5. `swift test` (`ParamTableTests` check every param's range and default, that every choice has a label for each
   value, and the LFO destinations).

App (`App/Model/`):
6. Put it on a page in `Page.swift`: a section of `Page.sections(mode:…)`; an insert's in its row of the insert table
   (`SCInsert`'s `Info`); an EQ stage's in `EQBand`. Formatting comes from its `SCUnit`.
7. A choice wider than a knob: its columns in `Page.columnSpan`.
8. If another setting makes it do nothing, grey it out in `isDisabled` (`AppModel+Params.swift`); an effect setting only
   one of its types or keys uses is left off the panel instead (`shownParams`).
9. Projects save params by name, and choices by label too: a param missing from an older project loads at its
   default. Renaming a param later: add the old name to `formerNames` (`Project.swift`). Renaming or reordering a
   choice's labels: older projects fall back to the saved number, so keep its values' order.
10. Build the app and run the app tests.

## Conventions

- Swift 6 language mode, strict concurrency. UI/model types are `@MainActor`.
- C++20, no exceptions or RTTI needed on the audio path, namespace `sc`.
- Parameter values are stored in plain units (ms, semitones, 0–1…); knobs work in normalized
  space via `sc_param_to_norm` / `sc_norm_to_param` (which apply each param's curve).
- Commit messages: imperative, short subject.
