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
4. **Few controls, deep pages.** S4-style: select a track, page through its devices, 4×N knobs.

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
- [x] Grain mode: position, size, density, spray, pitch, stereo spread, scan (pitch and scan follow the tape speed)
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
- [ ] Echo canceller: once it has been stable in real sessions, remove the diagnostics (the DEBUG echo log in
      `AudioEngine.swift`, its wrappers in `CoreEngine.swift`, and `sc_echo_stats`, `sc_echo_path_profile` and
      `sc_echo_filter_updates` in the C API; keep `EchoCancelTests` and the `sc_echo_resets` /
      `sc_echo_reduction_db` they use)
- [ ] Import audio from Files; export loops / master recording
- [ ] Overdub undo (one level, snapshot on overdub start)
- [ ] Loop-length quantization: lock later loops to multiples/divisions of the first loop
      (a global "tape clock" so tracks stay in phase)
- [x] Waveform calipers: drag start/end, drag inside to move the window
- [ ] Waveform gestures: pinch to zoom, tap to set grain position
- [ ] Better varispeed overdub (interpolated write head) and loop-seam crossfade on record end
- [ ] Handle sample-rate changes on route change without wiping loops (resample buffers)
- [ ] Haptics, accessibility labels, landscape/iPad layout
- [x] Show mute/solo status in track button. Disable non-playing track buttons.
- [x] Do not allow saving over other projects - save button only appears for loaded project.
- [ ] Detect project changes. If no changes do not warn when new/changing project.

## Phase 3 — deeper modulation & performance

- [ ] More modulators: envelope follower (input or another track), random walk, step-shape "pattern"
      LFO, per-slice envelopes
- [x] Mod-of-mod (LFO → LFO rate/depth), macro knobs, per-mod smoothing/slew
- [ ] Per-track insert FX (tape saturation model, comb/resonator)
  - [x] Bitcrusher (bit depth + sample-rate hold) and ring modulator, before the filter, all modulatable
  - [x] Phaser (8-stage, feedback) and stereo chorus, after the ringmod, all modulatable
- [ ] Scenes/snapshots of all params with morphing
- [ ] Slice editing: transient detection, manual slice points
- [ ] When starting new project, reset the view
- [ ] More fx
  - [x] Reverse delay
  - [x] Pitch shifter (with doubler)
  - [x] Comb filter
  - [ ] Time stretch
  - [ ] Grain delay
  - [ ] Resonator
  - [ ] Compressor (can it replace normalize?)
  - [ ] EQ - per track or master?
  - [ ] Allow disabling of all fx on track

## Phase 4 — integration

- [ ] MIDI: clock in/out, CC learn, note → slice/grain pitch (playable "poly" mode)
- [ ] Ableton Link
- [ ] AUv3 version of the engine
- [ ] Inter-app/AirPlay routing polish, Bluetooth latency compensation

## Known limitations of the first iteration

- Changing the hardware sample rate (e.g. plugging in an interface) clears loops.
- Overdub at speeds far from 1× writes sample-and-hold style (slight aliasing).
- No autosave: unsaved work is lost when the app is killed.
- iPhone UI is portrait-only.
