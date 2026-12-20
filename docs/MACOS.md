# Spool on macOS — plan

Goal: a native macOS app built from the same code as the iOS app. The DSP core and the SwiftUI are shared; the
platform edges live in their own module. **No layout changes at first**: the Mac app shows the phone layout in a
portrait-shaped window. A desktop layout comes later (phase 4).

## Where we start from

- **Core: ready.** `SamplerCore` already declares `.macOS(.v15)` and `swift test` runs on the Mac. Nothing in the C API
  is iOS-specific.
- **Model: almost ready.** `AppModel` has one UIKit call (`UIApplication.shared.applicationState` in `tick()`).
  `Project.swift` uses the Documents folder, which works on macOS (inside the sandbox container).
- **Audio host: the main job.** All of `AudioEngine.swift` is built on `AVAudioSession` and `UIApplication`
  notifications. Neither exists on macOS, and on macOS AVAudioEngine itself can't be used either (spike results below).
- **UI: a handful of UIKit spots** in about 8k lines of SwiftUI:
  | File | iOS-only part | macOS replacement |
  |---|---|---|
  | `Theme.swift` | dynamic `UIColor` | `NSColor(name:dynamicProvider:)` |
  | `LFOShapeIcon.swift` | `UIGraphicsImageRenderer` | a plain `CGContext` → `Image` (works on both) |
  | `TapOrDoubleTap.swift` | `UITapGestureRecognizer`, haptic | `NSGestureRecognizerRepresentable` + `NSClickGestureRecognizer` (macOS 15) |
  | `FXChain.swift` `HoldDrag` | `UILongPressGestureRecognizer` | `NSPressGestureRecognizer` |
  | `CornerInsetReader.swift` | `UIView` safe-area insets | zero insets |
  | `HeaderBar.swift` | `openSettingsURLString` | System Settings → Privacy → Microphone |
  | `ProjectsSheet.swift` | `navigationBarTitleDisplayMode` | nothing |
  | `Settings.bundle` | licences in iOS Settings | About panel credits (`Credits.rtf`): still no in-app screen |

  `DragGesture`, `MagnifyGesture` (trackpad pinch), `contextMenu` (right-click), `.sheet` and `.sensoryFeedback` all
  work on macOS as they are.

## Decision: native macOS target, not Mac Catalyst

Catalyst's `AVAudioSession` gives no real device choice, buffer size or route information, which a music app needs;
the UI cost of going native is the 8 spots above. Native it is.

## Spike results (2026-12-20)

Run on an M-series MacBook Pro (macOS 27.2) with throwaway probes (not in the repo).

1. **AVAudioEngine can't do it on macOS.** Its input and output nodes share one AUHAL I/O unit, so they share one
   device. For the system defaults it makes its own hidden aggregate (`CADefaultDeviceAggregate`). Pointing it at any
   other device with both input and output (our own aggregate, even of the built-in mic + speakers) leaves its node
   formats at 0 channels and `start()` fails (`IsFormatSampleRateAndChannelCountValid(outputHWFormat)`), whether set
   through `AUAudioUnit.setDeviceID` or the raw `kAudioOutputUnitProperty_CurrentDevice`. Output-only switching works.
   So AVAudioEngine could only ever use the system default devices.
2. **A raw AUHAL on a private aggregate device works.** Aggregate = output device as clock master + input device with
   drift compensation, created private (`kAudioAggregateDeviceIsPrivateKey`), so nothing shows in Audio MIDI Setup.
   Full duplex at 128 frames:
   - built-in mic + speakers, 15 s: live mic signal, 0 gaps, 0 errors;
   - **iPhone Continuity mic (its own clock) + Mac speakers, 90 s: live mic signal, 0 gaps, 0 errors.** The drift
     compensation happens in Core Audio; the app sees one clock.
   - Each I/O cycle calls the input callback, then the output callback, with the same frame count and a fixed sample
     time offset. So per cycle: `sc_process_input` then `sc_render`, exactly as on iOS. The core needs no change.
3. **Device facts are all readable** through the HAL: the built-in mic and speakers share a clock domain (no drift
   between them); latencies (speakers: 70 + safety 74 + stream 690 frames; mic: safety 50 + stream 1439 frames);
   buffer size range 15…4096 frames, settable per device; built-in speakers are transport `bltn` with data source
   `ispk`, which is how muting on mic overdubs and the echo canceller know the output is the speaker.
4. **Mic permission:** a process with no mic permission gets 0 channels from any aggregate that contains a mic, so
   without permission the host runs output only (as iOS does with its playback category).
5. Not tested: an input and output at **different nominal sample rates** (no such device here). Plan: set the input's
   rate to the output's when they differ; if the device refuses, tell the user, and run output only.
6. The iPad build ("Designed for iPad" on this Mac) wasn't run: it needs this Mac registered as a device in the
   developer account.

## Code structure

Everything platform-specific goes into one new local package, `Packages/SpoolPlatform`, beside `SamplerCore`. The app
target's own sources then have **no `import UIKit` / `import AppKit` and no `#if os`**, except a small `App/Mac/`
folder for Mac-only scenes (excluded from the iOS target).

```
Packages/
  SamplerCore/                      unchanged: C++ DSP + C API
  SpoolPlatform/                    new; platforms iOS 18, macOS 15; depends on SamplerCore
    Sources/AudioHost/
      AudioHost.swift               public, shared: Status, start(), mic permission, the restart queue, finishTakes
      AudioHostCore.swift           the protocol the app's CoreEngine conforms to (sample rate, realtime handle,
                                    track status, record command, speaker mute, io latency): CoreEngine stays in the app
      RealtimeIO.swift              the per-cycle glue, nonisolated: note render time, sc_process_input, sc_render
      iOS/SessionDriver.swift       #if os(iOS): today's AVAudioSession + AVAudioEngine code, moved
      macOS/HALDriver.swift         #if os(macOS): AUHAL full duplex, preallocated input buffer, private aggregate
      macOS/AudioDevices.swift      #if os(macOS): device list, defaults, change listeners, buffer size, latency, speaker
      macOS/DevicePlan.swift        pure value logic (which devices, aggregate or not, latency sum, is-speaker) from
                                    plain device descriptions: unit tested with fakes
    Sources/PlatformUI/             SwiftUI shims, one file per shim, each with both platforms inside #if os
      DynamicColor.swift            Color(light:dark:) from hex
      TemplateImage.swift           Path → template Image
      TapOrDoubleTap.swift          moved from App/UI
      HoldDrag.swift                moved out of FXChain.swift
      CornerInsetReader.swift       moved from App/UI (zero on macOS)
      SystemSettings.swift          the URL of the mic privacy settings
      AppActivity.swift             is the app in front / visible (replaces UIApplication.applicationState)
    Tests/AudioHostTests/           swift test on the Mac, no simulator: DevicePlan
App/                                shared app code (both targets)
App/Mac/                            macOS target only: Settings window (devices, buffer size), later menu commands
```

Why this split: the audio host is the one piece with real platform logic, and as a package target its Mac device
logic runs under `swift test` like the core does. The UI shims are small, but in one module they keep the `#if os`
out of ~30 view files. `CoreEngine` stays in the app behind a protocol, so the host doesn't need the app's types and the
app's API to the core doesn't become `public`.

`project.yml`: `Spool` (iOS) and `SpoolMac` (macOS 15) app targets over the same `App/` sources (`App/Mac/` excluded
from iOS), both depending on `SamplerCore`, `AudioHost` and `PlatformUI`; `SpoolTests` (iOS) and `SpoolMacTests`
(macOS) over the same `Tests/SpoolTests` sources. The Mac target: App Sandbox, `com.apple.security.device.audio-input`,
`com.apple.security.files.user-selected.read-write`, `NSMicrophoneUsageDescription`.

## Phases

### 1. Restructure, iOS unchanged — done (2026-12-20)
Created `SpoolPlatform`; moved the iOS audio code (`iOS/SessionDriver.swift`, behind the public `AudioEngine` and the
`AudioHostCore` protocol) and the UI shims into it. The shims already have their macOS halves (small, untried on a
Mac until phase 2); `macOS/HALDriver.swift` is a placeholder reporting a failure. The package builds for macOS with
`swift build`. The iOS app builds and its 190 tests pass.

### 2. It runs on the Mac — built (2026-12-20)
Done: `SpoolMac` / `SpoolMacTests` targets (product and module both named Spool, so the app tests run unchanged);
`HALDriver` on the default devices; `DevicePlan` tests; the window (`defaultSize`, min size, no New Window). The
gesture shims became view modifiers (`.tapOrDoubleTap`, `.holdDrag`): attaching an `NSGestureRecognizerRepresentable`
with `.gesture` needs macOS 26, so on macOS they are plain SwiftUI gestures (a mouse has no scroll-versus-tap
conflict). The app tests pass on both platforms. Still to check by hand: a mic take, an overdub, save / load.

Learnt the hard way: HAL change notifications come for many reasons, our own aggregate settling in among them.
Restarting on each one looped (a fresh aggregate every ~40 ms, the clock stalled, takes cut off). The driver now
listens to the real devices only, never its aggregate, and restarts only when the plan changes
(`DevicePlan.sameDevices`: devices, rates, channels, data source; not latencies). Its restarts are logged:
`log stream --predicate 'subsystem == "com.mdq3.spool"'`.

Planned:
- `SpoolMac` / `SpoolMacTests` targets; the macOS halves of the shims.
- `HALDriver`: the system default input and output, joined in a private aggregate when they differ; output only
  without mic permission; 256-frame buffer; restart on default-device changes and when a device disappears; IO latency
  from the HAL; speaker detection. `ProcessInfo.beginActivity(.latencyCritical)` while running (no App Nap).
- One `Window` (one engine): default about 480 × 900 pt, minimum about 400 × 700, the layout as it is.
- Done when: records from the mic, loops, saves / loads a project; `swift test` (both packages) and both app test
  bundles pass. Bonus: app tests on the Mac run without a simulator.

### 3. Device choice and Mac interactions
- Settings window (⌘,): input and output pickers (following the system default unless one is picked; remembered by
  device UID), buffer size 64…1024, echo cancel Auto / On / Off (display speakers next to the built-in mic also leak).
- Knobs: scroll wheel turns them, ⌥-drag fine. Key commands with a menu (`CommandMenu`, also on iPad keyboards):
  Space play / stop, R record, 1–4 tracks, ←/→ pages, Esc folds the tray, ⌘N / ⌘O / ⌘S / ⇧⌘S. Pointer cursors and
  `.help` tooltips.

### 4. Desktop layout (later)
A wide window with the device page beside the waveform, designed together with the iPad / landscape roadmap item. Mac
window sizes added to `docs/LAYOUT_TESTING.md` then.

### 5. Shipping
Developer ID + notarisation, or the Mac App Store (universal purchase with iOS). Mac app icon variant.

## Docs to update along the way
`CLAUDE.md` (the package, the two targets, Mac build / test commands, the Mac audio host); `docs/ROADMAP.md`.

## Risks
- Different nominal rates on input and output (untested, see spike 5).
- The echo canceller is tuned for an iPhone's speaker and mic; a MacBook's path is longer. Add a MacBook-like room
  to `EchoCancelTests` if it struggles.
- AirPods: their mic switches them to the low-quality hands-free profile. Default the input to the built-in mic when
  the output is Bluetooth.
