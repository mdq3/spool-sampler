# Layout testing

Everyday UI work is checked on the **iPhone 15 Pro Max** simulator only: the reference device, the same size as the
developer's phone. **Extended layout validation** is the comparison below: every screen on each baseline device,
screenshotted, then put side by side. Run it when asked to, or before a release.

## Baseline devices

From the smallest current iOS screen up to the largest. Together they cover every screen size in use.

| Folder | Simulator | Screen (pt) | Why |
|---|---|---|---|
| `se-3` | Spool SE 3 (iPhone SE 3rd gen) | 375 × 667 | Smallest still supported: home button, no notch, 265 pt shorter than the reference |
| `13-mini` | Spool 13 mini | 375 × 812 | Narrowest with a notch |
| `17e` | iPhone 17e | 390 × 844 | Entry model; the most common size (also iPhone 12–14) |
| `17` | iPhone 17 | 402 × 874 | Current standard size (also 16 Pro / 17 Pro) |
| `15-pro-max` | iPhone 15 Pro Max | 430 × 932 | **Reference** (also 15/16 Plus) |
| `18-pro-max` | iPhone 18 Pro Max | 440 × 956 | Largest |

The two "Spool …" simulators aren't Xcode defaults; `scripts/layout/prepare.sh` creates them when they're missing.

## Running it

1. Build for the simulator:
   ```bash
   xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim build
   ```
2. Get the devices ready. This boots them, installs the build, grants the mic (so no permission prompt), switches on
   dark mode (new simulators start in light mode) and sets a 9:41 status bar:
   ```bash
   scripts/layout/prepare.sh
   ```
3. On each device, launch Spool and screenshot the screens below, saving each one as
   `build/screenshots/<folder>/<NN-name>.png`:
   ```bash
   xcrun simctl io <udid> screenshot build/screenshots/<folder>/<NN-name>.png
   ```
   Drive the app with the iOS Simulator tool: attach, launch, tap, screenshot. Each simulator needs access granted
   once in Desktop's simulator panel, and at most 4 panels can be attached at a time (detach the ones you're done with).
4. Build the side-by-side sheets in `build/screenshots/compare/`:
   ```bash
   python3 scripts/layout/compare.py
   ```

`build/` is gitignored, so the screenshots stay local.

## Screens

| File | How to get there |
|---|---|
| `01-home` | Launch (drawer closed) |
| `02-tape` | TAPE tab |
| `03-mode-loop` | MODE tab → LOOP |
| `04-mode-slice` | MODE → SLICE |
| `05-mode-grain` | MODE → GRAIN |
| `06-fx` | FX tab |
| `07-lfo` | LFO tab |
| `08-mix-mixer` | MIX tab → MIXER |
| `09-mix-eq` | MIX → EQ |
| `10-mix-buses` | MIX → REVERB / DELAY |
| `11-mix-clock` | MIX → metronome button |

When a page or a tab is added, add a row here.

## What to look for

- **Cut-off rows:** a row of knobs sliced by the bottom of the drawer looks broken rather than scrollable. The drawer
  scrolls, but its last row should either fit or be clearly below the fold.
- **Header squeeze:** the project name button gives way first on narrow screens (on the SE it shrinks to just the
  folder icon).
- **Tab bars:** on 375 pt wide screens the MIX tabs (MIXER · EQ · REVERB / DELAY · clock) only just fit.
- Tracks are empty in this pass, so it checks layout, not waveforms. Light mode isn't covered.

## Findings, 2026-12-17

The reference device and the 18 Pro Max fit every screen. On smaller phones nothing overlaps, but:
- Project name: squashed on everything narrower than a Pro Max ("UNT…" on the 17, "U…" on the 17e, folder icon only on
  the SE).
- 17 and 17e: the last row is cut off on TAPE, MIXER and REVERB / DELAY.
- SE: most pages scroll below the fold. The EQ's knobs were hidden until the EQ got its own tab (it no longer has a
  header row); now only their labels are clipped.
- 13 mini: not captured yet (simulator access hadn't been granted).
