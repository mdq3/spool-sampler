# Spool roadmap

## Vision

A pocket tape-loop instrument: capture anything (mic, line in, the app's own output), then
mangle it with tape varispeed, chopping, granular clouds and lots of loop-locked modulation.
No sequencer: rhythm emerges from **loops, slices triggered by the tape head, and LFOs**.

Design pillars
1. **Capture is instant.** One button records; the first loop defines its own length.
2. **Everything is a tape.** Every track has a moving tape head; chop slice triggers and synced LFOs
   are locked to it, so speed/brake bend the rhythm too.
3. **Modulate anything.** Each track has LFOs that can target almost every parameter.
4. **Few controls, deep pages.** Select a track, page through its devices, 4×N knobs.

## Phase 1 — first playable iteration (this commit)

- [x] C++ DSP core in a Swift package with a C API, offline tests (`swift test`)
- [x] AVAudioEngine host: mic in (sink node) → core → out (source node), low-latency session
- [x] 4 tracks, 30 s stereo loop buffer each
- [x] Looper: record → loop → overdub (feedback/decay), play/stop with tape brake, clear, retrigger
- [x] Record source: input or **resample** the master output
- [x] Tape (shared by all modes): varispeed −2…+2 (reverse), loop window set by draggable start/end calipers on the waveform, brake
- [x] Loop mode: plays straight from the tape head
- [x] Loop mode params: wow/flutter, hiss (hiss, dull top, dropouts), second read head, bounce
- [x] Chop mode: N slices (each triggered as the tape head reaches it), order (fwd/rev/random/pendulum), gate, chance, attack
- [x] Grain mode: position, size, density, spray, pitch, stereo spread (pitch follows the tape speed; an LFO on position scans)
- [x] Per track: DJ filter + resonance, drive, level, pan, delay & reverb sends
- [x] 4 LFOs per track: 8 shapes, free (Hz) or loop-synced, depth, any modulatable destination
- [x] Master FX: ping-pong tape delay, FDN reverb with **shimmer**, input monitor, limiter
- [x] SwiftUI UI: track pads, live waveform (loop window, playhead, slices, grains), transport,
      device pages with knobs showing live modulation (TAPE → LOOP/CHOP/GRAIN → MIX → FX → MOD, plus MASTER)

## Phase 2 — make it a usable instrument

- [x] Projects: save / save as / load / delete (loops to CAF, params to JSON by name)
- [x] Record over the built-in speaker: duck the playback while recording from the mic, and an echo canceller
      (adaptive filter, no gating) that takes the playback out of the mic; mono output while cancelling, learning
      paused while something is played into the mic (coherence), no resets from quiet passages
- [ ] Echo canceller: optional residual suppression knob, if the leftover bleed bothers on device
- [x] Echo canceller: once it has been stable in real sessions, remove the diagnostics (the DEBUG echo log in
      `AudioEngine.swift`, its wrappers in `CoreEngine.swift`, and `sc_echo_stats`, `sc_echo_path_profile` and
      `sc_echo_filter_updates` in the C API; keep `EchoCancelTests` and the `sc_echo_resets` /
      `sc_echo_reduction_db` they use)
- [ ] Import audio from Files; export loops / master recording
- [ ] Overdub undo (one level, snapshot on overdub start)
- [ ] Tempo clock and loop-length quantization (one shared clock; BPM is quarter notes, x/8 meters click eighths)
  - [x] Clock + metronome: tempo (typed or tapped), time signature, click (off / while recording / on) with
        downbeat accent and its own level, kept out of resampling and the duck; beat indicator in the transport
  - [x] Click kept out of mic takes on the speaker (`ClickCanceller`: per-accent echo templates learnt from the
        known clicks, overtones included; residue suppressed in the click's bands where nothing played masks it;
        the click ducked with the loops). The count-in learns each accent's click before the take (a click not yet
        learnt is only cut, about 24 dB, if the band is quiet)
  - [x] Count-in (a bar, always while the click is on): REC on an empty, playing or stopped track arms it,
        it counts down on the pad, REC button and waveform, and starts recording (exactly on the downbeat's frame)
        or overdubbing on the downbeat (with the clock running: after the rest of the bar, then whole bars)
  - [x] Quantized recording (BARS: Free / Auto / 1–16 bars): starts on a downbeat, fixed lengths stop by
        themselves, Auto (and stopping a fixed length early) rounds to the nearest bar (records on to it, or trims
        back and plays on in step); frame-exact, so whole-bar loops never drift from the clock or each other
  - [x] Mic takes and overdubs shifted back by the round-trip latency (route's output + input latency + a buffer,
        plus the echo canceller's 64 frames)
  - [x] First loop sets the tempo (when no tempo is set: BPM from its length and the bars setting). Tried and
        taken out (2026-12-14): a first loop with the click off in bars set TEMPO from its length; too complicated.
  - [x] Launch quantize (SYNC: Off / Beat / Bar): while the clock runs, PLAY on a stopped loop and retrigger wait
        for the next beat or bar and start on it at full speed (a paused loop resumes snapped back to its beat or
        bar), so a loop brought back is in step; PLAY shows CUED meanwhile, PLAY again cancels
  - [x] Tape page START/END dials mirroring the waveform calipers, each free or snapped to a fraction of a bar
        (1/16, 1/8, 1/4, 1/3, 1/2, 1 …): with START/END modulated, every pass plays a different in-time
        section of the loop
- [x] Waveform calipers: drag start/end, drag inside to move the window
- [ ] Waveform gestures: pinch to zoom, tap to set grain position
- [ ] Better varispeed overdub (interpolated write head) and loop-seam crossfade on record end
- [x] Handle sample-rate changes on route change without wiping loops (resample buffers)
- [ ] Haptics, accessibility labels, landscape/iPad layout
- [x] Show mute/solo status in track button. Disable non-playing track buttons.
- [x] Do not allow saving over other projects - save button only appears for loaded project.
- [x] Detect project changes. If no changes do not warn when new/changing project.

## Phase 3 — deeper modulation & performance

- [x] More modulators: envelope follower (input or another track), random walk, step-shape "pattern"
      LFO, per-slice envelopes
  - [x] Envelopes: any LFO slot can be an envelope (TYPE), fired by the track's own level (THRESH), each slice, the
        clock (a note value) or the loop wrap; ATTACK / DECAY, bipolar DEPTH
  - [x] Input trigger (envelopes and sequences): hits on what the track records from (REC SOURCE: the mic or the mix)
  - [x] RESPOND TO on Level and Input envelopes: Threshold, or Loudness (follows how loud it is, continuously)
  - [ ] Envelope SOURCE for Level: another track (sidechain)
  - [ ] Level detector meter on the envelope's page: what the detector hears (`envLevel_`, the source before the
        inserts) against THRESH and the re-arm level (half of it), flashing as it fires; true in every mode, unlike
        the waveform's threshold line (hidden in Grain mode, loose in Chop or with the source modulated)
  - [x] Step pattern: a slot can be a sequence (TYPE) of 8 steps, each step picked by the loop's phase (the
        default), the slice playing (Chop: its index), the clock's notes or each hit over THRESH; DEPTH, GLIDE; a step
        editor under its controls (snaps to semitones on a pitch)
  - [ ] Random walk
- [x] Mod-of-mod (LFO → LFO rate/depth), macro knobs, per-mod smoothing/slew
- [x] Per-track insert FX (tape saturation model, comb/resonator)
  - [x] Bitcrusher (bit depth + sample-rate hold) and ring modulator, before the filter, all modulatable
  - [x] Phaser (8-stage, feedback) and stereo chorus, after the ringmod, all modulatable
  - [x] Distortion (soft / hard clip, sine and triangle wavefolders, rectifier; BIAS for even harmonics), replacing the
        mixer strip's DRIVE (older projects load it as the distortion, last in the chain)
  - [x] Formant filter type: FILTER morphs U-O-A-E-I, RESONANCE sharpens, SIZE moves the formants
- [ ] Scenes/snapshots of all params with morphing
- [ ] Slice editing: transient detection, manual slice points
- [x] When starting new project, reset the view
- [ ] More fx
  - [x] Reverse delay
  - [x] Pitch shifter (with doubler)
  - [x] Comb filter
  - [x] Compressor insert (soft knee, MAKEUP, MIX for parallel compression), keyed by itself, the clock (pumping on
        a note value) or another track's output; gain reduction metered on its panel
  - [x] Time stretch: KEEP PITCH on the TAPE page (Loop: Signalsmith Stretch read ahead of the head; Grain: grains
        keep PITCH), "Stretch to …x" on the pad menu when off the clock
    - [x] Chop mode: slice-based (slices at their own pitch, cut short or stopping at their end)
    - [ ] Chop with Signalsmith (smooth on sustained sounds; needs slice choices made a lookahead early)
    - [x] Overdubs on a stretched track (the input pitched to the tape before it is written)
  - [ ] Grain delay
  - [ ] Resonator
  - [x] Compressor (can it replace normalize?)
  - [x] EQ: per track, after the drive: high pass, three bands (bell / shelf), low pass; a graph with draggable nodes over a live pre/post spectrum, opened from the mixer strip's EQ button
  - [ ] Allow disabling of all fx on track

## Phase 4 — integration

- [ ] MIDI: clock in/out, CC learn, note → slice/grain pitch (playable "poly" mode)
- [ ] Ableton Link
- [ ] AUv3 version of the engine
- [ ] macOS app (native SwiftUI target sharing the code; plan in `docs/MACOS.md`)
  - [x] Projects as files with the native Save / Open dialogs on the Mac (`docs/MACOS.md`)
  - [x] Projects shared as one `.spoolz` file (any app), tapes saved as Apple Lossless (`docs/MACOS.md`)
  - [x] Document icons for `.spool` and `.spoolz`: a white page with the header's tape logo and SPOOL / SPOOLZ (`App/iOS/DocumentIcons`, `App/Mac/SpoolDocument.icns`, `SpoolArchive.icns`; the share sheet's preview, `SharedProject` in Assets)
  - [x] Pointer cursors by what is under the mouse on the Mac (`docs/MACOS.md`)
- [ ] Projects in iCloud: a project made on the iPhone, iPad or Mac opens on any of them (`docs/MACOS.md`, "Projects
      as files and iCloud"). Comes with, or before, the Mac's Save / Open dialogs: both need projects to be files.
  - [x] A project is one document package (its JSON and samples) with its own file type, the same on every platform
  - [x] Saved in the app's iCloud Drive folder (Spool, seen in Files and Finder), or on the device when iCloud is off
  - [x] Listing, downloading on demand and conflicts handled (a project edited on two devices at once)
  - [x] The phone's projects brought in (2026-12-20; the Mac's own folder isn't: it saves where its dialogs say)
  - [ ] Watch for signing in / out of iCloud while the app runs (today: on the next launch)
  - [ ] Saves rewrite only the tapes that changed, so a save syncs less
- [ ] Inter-app/AirPlay routing polish, Bluetooth latency compensation

## Shipping

The App Store only, at first: macOS, and iOS for iPhone and iPad, as one app record (universal purchase; plan in
`docs/MACOS.md`, Shipping). No notarised download for now.

- [ ] App Store Connect record for `com.mdq3.spool`, macOS and iOS
- [ ] TestFlight builds for both
- [ ] Privacy details (microphone; no data collected), screenshots, description
- [ ] Mac-specific icon (optional)

## Product website

- [ ] Use marketing guide to create screenshots of app https://developer.apple.com/app-store/marketing/guidelines/
- [ ] Create website

## Known limitations of the first iteration

- Overdub at speeds far from 1× writes sample-and-hold style (slight aliasing).
- No autosave: unsaved work is lost when the app is killed.
- UI is portrait-only.
