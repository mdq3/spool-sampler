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
  | `Settings.bundle` | licences in iOS Settings | the Acknowledgements window (About Spool → Acknowledgements…), read from the same plist |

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
conflict). The app tests pass on both platforms. Checked by hand: mic takes, the FX rail (click, double click, drag). Still to
check: save / load.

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

### 3. Device choice and Mac interactions — built (2026-12-20)
Done:
- Each platform has its own `@main` (`App/iOS/SpoolApp.swift`, `App/Mac/SpoolApp.swift`) over the shared
  `SpoolWindow` scene, so the Mac's Settings scene stays in `App/Mac/` and the shared code has no `#if os`.
- Settings window (⌘,), `App/Mac/AudioSettingsView.swift` over `AudioEngine.devices` (`AudioDeviceSettings`,
  `@Observable`, in AudioHost/macOS): output and input pickers (System Default, following it, unless a device is
  picked; remembered by UID, with its name shown while it's unplugged; input None closes the mic), buffer size
  64…1024 (default 256), and what is running (devices, rate, buffer, round trip). A change restarts audio, ending any
  take. `DevicePlan.make` takes the choices; a chosen device that is gone, or lacks that side, falls back to the
  default. Tested (`DevicePlanTests`, `AudioDeviceSettingsTests`).
- Knobs: the scroll wheel turns them (a notch is a step of a discrete knob or 1/50 of the travel; a trackpad as a
  drag of the same distance), ⇧ or ⌥ held for steps 8× finer, dragging or scrolling (re-anchored mid-drag, no
  jump); full name as a tooltip. Shims: `.onScrollWheel`, `PointerModifiers.fine`.
- Single keys (`AppModel.handleKey`, `KeyCommandTests`): Space play / pause, R record, S stop, 1–4 tracks, ← →
  pages (the first opens the tray), Esc folds it. They come through `.onPlainKey`, a key monitor that stands aside
  while a text field is typed in or a sheet is up: as menu shortcuts they'd fire while a project is being named.
- Menus (`SpoolCommands`, shared, so an iPad keyboard gets them too): File New Project ⌘N, Projects… ⌘O, Save ⌘S
  (an untitled project is named first), Save As New… ⇧⌘S; Transport (Play / Pause, Record, Stop); Track 1–4 ⌘1–⌘4.
  They open the projects sheet through `Navigation.projects` (`ProjectsRequest`), which goes straight to the prompt.
- The projects sheet has a Done button on the Mac (`.sheetCloseButton`, Esc) and a minimum size.
- Tooltips with the keys on the transport buttons.

Echo cancel (added after): Settings' **Listening On**, Automatic / Speakers / Headphones (`ListeningOn`, saved, applied
without a restart), says whether the mic hears the output (`sc_set_mute_on_mic_overdub`, `DevicePlan.micHearsOutput`):
on speakers the TAPE page's ECHO CANCEL and DUCK apply. Automatic takes only the built-in speaker as speakers; desk
monitors or a display's speakers are Speakers, by hand. (Not a second echo cancel switch: the TAPE page's is the one.)

### To do: projects as files and iCloud (all platforms), with the Mac's native file dialogs
Goal: a project made on the iPhone, iPad or Mac opens on any of them, and the Mac saves and opens projects with the
system's dialogs instead of the projects sheet. The two shape each other, so they are planned together:

- **A project is a file — done (2026-12-20).** `Name.spool`, a package (`project.json` and the `trackN.caf` samples)
  of the exported type `com.mdq3.spool.project` (conforms to `com.apple.package`, declared in both targets'
  Info.plist), so Finder and Files show one item. The file is the project: `ProjectInfo.id` is the package's URL
  (normalised), its name is the file's (renamed in Finder, renamed in Spool); a new one takes a free name ("Jam 2"),
  made fit for a file (`ProjectStore.fileName`). Projects saved before (folders named by a UUID) are moved into
  `Name.spool` packages the first time the list is read; builds from before this change no longer see them. A save is
  staged in the system's item-replacement folder for the destination (where a sandboxed app may write) and swapped in.
- **Smaller, and sent as one file — done (2026-12-20).** Tapes are saved as 24-bit Apple Lossless in their `.caf`
  files (about a third of the 32-bit float they were; older projects' float files still load, and are converted the
  next time they are saved). A tape louder than full scale is scaled down to fit and back up on loading
  (`ProjectData.Track.tapeScale`). Share (each card in the iPhone's projects sheet; the Mac's File > Share…, the
  project as saved) sends one `.spoolz`: the package zipped, stored (`ZipArchive`, a plain zip: renamed `.zip`, any
  unzip tool opens it), type `com.mdq3.spool.archive`, made only once a way to send it is picked (`SharedProject`,
  Transferable). Spool opens a `.spoolz` on both: the iPhone brings it into its projects folder (as a `.spool`); the
  Mac opens it as an untitled project named as it was (`AppModel.openArchive`), saved where the Save dialog says.
  Document icons: a white page with the header's tape logo (`SpoolLogo`'s geometry) and SPOOL / SPOOLZ, as PNGs on
  iOS (`App/iOS/DocumentIcons`, `UTTypeIconFiles` + `CFBundleTypeIconFiles`) and whole `.icns` on the Mac
  (`App/Mac/SpoolDocument.icns`, `SpoolArchive.icns`, `UTTypeIconFile` + `CFBundleTypeIconFile`; drawn by us rather than
  the system's page with a badge, so both platforms look the same). The share sheet's preview uses the `.spoolz` one
  (`SharedProject` in Assets). macOS caches type icons: a Mac that saw older ones may show them until it restarts.
- **iCloud Drive, not CloudKit.** Projects are files with large audio in them: iCloud Drive syncs files and keeps
  them in a folder the user sees (Files, Finder), downloading on demand; CloudKit would mean a database and
  re-implementing that. The app's ubiquity container's `Documents` shows as a "Spool" folder in iCloud Drive.
  With iCloud off (or not signed in) the same packages go in the local Documents folder.
- **What that needs in code** (a `ProjectLibrary` in the app, or a module of SpoolPlatform if it grows): reads and
  writes through `NSFileCoordinator`; the list from an `NSMetadataQuery` over the container (it sees projects not yet
  downloaded and updates as other devices save); starting a download when one is opened, and showing it as it comes;
  conflicts (`NSFileVersion`: the same project saved on two devices offline) resolved by keeping both, the other as
  "… (from iPad)"; the samples written once and not rewritten on every save, so a save syncs only what changed.
- **Mac — done (2026-12-20).** The usual single-window way, without autosave or versions (perhaps later): File >
  New ⌘N, Open… ⌘O (the Open dialog), Open Recent (with Clear Menu), Close ⌘W, Save ⌘S (the Save dialog for a project
  never saved), Save As… ⇧⌘S (the copy becomes the open project). New, Open and quitting ask first when work would be
  lost: "Do you want to save the changes made to “Name”?", Save / Don't Save (⌘D) / Cancel. The dialogs and questions
  are sheets on the window. The header's project button opens the Open dialog. The title bar names the project, with
  its file's icon (drag it, ⌘-click it for the folder) and the close button's dot while it is edited. A `.spool`
  opened from Finder or dropped on the Dock icon opens in the window (`CFBundleDocumentTypes`, Mac only;
  `AppDelegate.application(_:open:)`), instead of the last project at launch. The window is a single `Window` on the
  Mac (`PlatformUI/MainScene`); started by opening a file, SwiftUI doesn't put it up, so the delegate does
  (`openWindow`, handed over by `MacCommands`). Closing it quits from a run-loop timer, never from a main-queue block:
  the quit waits for its async question on the main queue, which a waiting block of that queue would hold up (the
  stuck quit of 2026-12-20). Code: `App/Mac/ProjectFiles.swift` (the
  dialogs and questions), `FileCommands.swift` (the menu); iOS keeps its items (`App/iOS/ProjectCommands.swift`).
  The last-open project and the recent ones are kept as security-scoped bookmarks (`PlatformUI/FileAccess`,
  entitlement `files.bookmarks.app-scope`), in the projects folder (`.last-open`, `.recent`), so they are found after
  being moved. The edited dot (`AppModel.isEdited`, `AppModel+Edited.swift`) compares the settings a few times a
  second and the tapes by the core's count of their edits (`SCTrackState.tapeEdits`), copying and comparing them only
  once they have changed and settled; the question on quitting still compares everything (`hasUnsavedChanges`).
- **iPhone / iPad.** The projects sheet stays, listing the iCloud folder (with a cloud badge for one not yet
  downloaded); later perhaps the system's document browser. **Opening a `.spool` from Files or AirDrop — done
  (2026-12-20):** a document type (iOS Info.plist, not opened in place), handled by `onOpenURL` (`SpoolWindow`,
  `AppModel.openHandedFile`): the handed copy (Documents/Inbox) is brought into the projects folder under a free name
  and loaded, or, with unsaved work, offered in the projects sheet, which asks first ("Load …?").
- **Built (2026-12-20), `App/Model/ICloudProjects.swift`.** At launch (`AppModel.start` → `useICloud`, before the
  last project reopens) the store moves to the container's `Documents` (`iCloud.com.mdq3.spool`, shown as "Spool" in
  iCloud Drive by `NSUbiquitousContainers`; raising `CFBundleVersion` makes the system reread that), when signed in;
  otherwise it stays in the device's Documents/Projects. The device's notes (`.last-open`, `.recent`: bookmarks) stay in
  its own folder (`ProjectStore.stateDirectory`). iOS (`movesLocalProjectsToICloud`) copies each project on the device
  into iCloud, numbered if the name is taken, and moves the original to Documents/Projects moved to iCloud (never
  deleted); the project open last becomes its copy. On the phone that brought in Blobby, Boop, Echo cancel test,
  Metronome test and Puffins, which then listed on the Mac. The Mac's own folder isn't brought in; its Save and Open
  dialogs start in the iCloud folder. Saves, loads and deletes are coordinated; a project not on the device (iOS's
  `.Name.spool.icloud` placeholder, the Mac's dataless file) is listed as "downloading", fetched in the background,
  and waited for when opened. An `NSMetadataQuery` (`ICloudWatch`) redoes the list as other devices change things and
  keeps a conflicting version as a project of its own ("Jam (iPad)"). Logged as `com.mdq3.spool` / `projects`.
  Not yet: noticing a sign-in or sign-out while running (next launch), saving only the tapes that changed.
- **Setup — done (2026-12-20):** the App ID `com.mdq3.spool` with iCloud and the container were registered by
  automatic signing (`-allowProvisioningUpdates`), and the Mac ("Red Dwarf II") as a development device.

### Closing and quitting (macOS) — built (2026-12-20)
One window, one engine: closing the window (its close button, File > Close ⌘W) quits the app, the same as ⌘Q
(`.closingQuitsApp`: the window's delegate is wrapped so `windowShouldClose` turns into `NSApp.terminate`; every other
delegate call goes on to SwiftUI's). The quit asks first when something would be lost (`AppModel.unsavedWork`,
`App/Mac/AppDelegate.swift`, which owns the model): a sheet on the window, "Do you want to save the changes to
“Name”?" (Save over it / Don't Save ⌘D / Cancel), or for a project never saved "Do you want to save this project?" with
a name field (Save saves it as new). A failed save says why and cancels the quit. Close ⌘W on Settings or About closes
only that window. Replacing the File menu's Save items took SwiftUI's Close with them: `MacCommands` puts it back.

### Pointer cursors (macOS) — built (2026-12-20)
`.pointerCursor(_:)` in PlatformUI (SwiftUI's `pointerStyle`, macOS 15; nothing on iOS), fixed or by where the pointer
is (`onContinuousHover`): ↕ (`frameResize(position: .top)`) over knobs, faders, step bars and the tray's grab handle;
↔ with a bar (`columnResize`) over the waveform where a drag moves a caliper (`CaliperGesture.pickTarget`), an open
hand inside the loop window (a drag moves it) and in scrub mode, closed while dragging; a hand over EQ nodes and reverb
pins within reach of a drag, closed while dragging; a crosshair on the delay pad (the puck jumps to the click); a
closed hand on an effect block while it's being reordered. Buttons and the rest keep the arrow, as Mac apps do.

### 4. Desktop layout (later)
A wide window with the device page beside the waveform, designed together with the iPad / landscape roadmap item. Mac
window sizes added to `docs/LAYOUT_TESTING.md` then.

### 5. Shipping
**Decided (2026-12-21): the App Store only, at first**, on macOS and iOS (iPhone and iPad); no Developer ID /
notarised download for now. One App Store Connect app record for the bundle ID `com.mdq3.spool` on both platforms, so
it's one purchase (universal purchase) and the iCloud projects are the same app's everywhere. That needs: the App
Store sandbox already in place on the Mac (it is: microphone, user-selected files, bookmarks, iCloud), distribution
signing (automatic signing makes the profiles), App Store icons for both, the privacy questions (the mic; no data
collected), screenshots per device size (see `docs/ROADMAP.md`, Product website), and TestFlight first on both. The Mac icon is in place: the iOS
artwork on Apple's rounded tile (824 on a 1024 canvas, with a shadow), at the `mac` sizes 16…512 @1x/@2x in
`AppIcon.appiconset` (a single "macos" 1024 entry is ignored by the Mac's asset compiler). Remake them if the artwork
changes; a Mac-specific design (macOS 26's layered Icon Composer icons) can come with shipping.

## Docs to update along the way
`CLAUDE.md` (the package, the two targets, Mac build / test commands, the Mac audio host); `docs/ROADMAP.md`.

## Risks
- Different nominal rates on input and output (untested, see spike 5).
- The echo canceller is tuned for an iPhone's speaker and mic; a MacBook's path is longer. Add a MacBook-like room
  to `EchoCancelTests` if it struggles.
- AirPods: their mic switches them to the low-quality hands-free profile. Default the input to the built-in mic when
  the output is Bluetooth.
