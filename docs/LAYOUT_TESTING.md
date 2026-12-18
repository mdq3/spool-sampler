# Layout testing

Everyday UI work is checked on the **iPhone 15 Pro Max** simulator only: the reference device, the same size as the
developer's phone. **Extended layout validation** is the comparison below: every screen on each baseline device,
screenshotted, then put side by side. Run it when asked to, or before a release.

It has four passes, run one at a time (a group of simulators each; the Mac only has memory for a few at once):
**phones**, the **iPhone Duo**, **iPads** full screen, and iPad **windows** (Split View, Slide Over, Stage Manager).
On iPad the app's window can be any size, so the windows pass matters as much as the iPad models: the layout has to
work at the width and height it is given, not the device's.

## Phones

From the smallest current iOS screen up to the largest. Together they cover every iPhone screen size in use.

| Folder | Simulator | Screen (pt) | Why |
|---|---|---|---|
| `se-3` | Spool SE 3 (iPhone SE 3rd gen) | 375 × 667 | Smallest still supported: home button, no notch, 265 pt shorter than the reference |
| `13-mini` | Spool 13 mini | 375 × 812 | Narrowest with a notch |
| `17e` | iPhone 17e | 390 × 844 | Entry model; the most common size (also iPhone 12–14) |
| `17` | iPhone 17 | 402 × 874 | Current standard size (also 16 Pro / 17 Pro) |
| `15-pro-max` | iPhone 15 Pro Max | 430 × 932 | **Reference** (also 15/16 Plus) |
| `18-pro-max` | iPhone 18 Pro Max | 440 × 956 | Largest |

## iPhone Duo

The foldable iPhone, screenshotted in both postures. Closed, the camera and status bar sit in a strip down the right
edge (not the top), so the safe area is lopsided: a check that nothing assumes the insets are top and bottom only.
Open, the inner screen is wider than it is tall, much shorter than any iPad.

| Folder | Posture | Screen (pt) | Why |
|---|---|---|---|
| `duo-closed` | closed (outer screen) | ≈ 466 × 678 | Right-hand safe area |
| `duo-open` | open (inner screen) | ≈ 951 × 669 | Wide and short: the tray has the least height |

Set the posture with the iOS Simulator tool's `set_posture` (closed / half_open / open); half open shows the same inner
screen as open, so it isn't captured. The Duo has two displays, so `simctl io … screenshot` needs one named:
`--display=1` is the outer screen and `--display=3` the inner (if they've moved, the error message without
`--display` lists them). Take each screen's shots in its own posture: the screen that's off comes out black and
sideways. Put the hinge back as it was after the pass.

## iPads

| Folder | Simulator | Screen (pt) | Why |
|---|---|---|---|
| `ipad-mini` | iPad mini (A17 Pro) | 744 × 1133 | Smallest iPad: in portrait only just wider than the 720 pt content column |
| `ipad-9` | Spool iPad 9th gen | 810 × 1080 | Home button and square corners: no bottom safe area (no home indicator under the tab bar) |
| `ipad-a16` | iPad (A16) | 820 × 1180 | The everyday iPad; stands in for the Airs (820 × 1180 and 1024 × 1366) |
| `ipad-pro-13` | iPad Pro 13-inch (M5) | 1032 × 1376 | Largest: the most margin beside the column |
| `ipad-mini-l` | iPad mini, landscape | 1133 × 744 | Shortest iPad screen |
| `ipad-pro-13-l` | iPad Pro 13, landscape | 1376 × 1032 | Widest |

Portrait on all four, landscape on the smallest and largest (rotate with the tool's `rotate`). The other iPads (Pro
11-inch, Air 13-inch, older Pros) fall between these sizes and aren't captured.

## iPad windows

On iPadOS 26 and later, Split View and Slide Over are window tiles: with **Windowed Apps** on, the window's controls
(the three dots at its top left) hold a menu, opened by a long press on the green one: *Move & Resize* (left, right,
top or bottom half), *Fill & Arrange* (fill, halves, thirds, quarters) and *Enter Slide Over*. Each tile is a fixed
size, so the captures can be repeated. Windowed Apps is on by default in new simulators (Settings → Multitasking &
Gestures, if one isn't). *Left half* can tuck the window off the left edge, showing the home screen: tap the edge
(x ≈ 20) to bring it back. Stage Manager's freely sized windows land between these sizes; the bottom-right corner of a window
resizes it by dragging, for spot checks.

| Folder | Device, tile | Window (pt, about) | Why |
|---|---|---|---|
| `win-pro-13-slideover` | Pro 13, Slide Over | ≈ 375 wide, full height | Phone width but iPad height |
| `win-mini-half` | mini portrait, left half | ≈ 365 × 1133 | Narrowest tile: about an iPhone SE's width |
| `win-pro-13-half` | Pro 13 portrait, left half | ≈ 510 × 1376 | Between phone and column width; tall |
| `win-pro-13-half-l` | Pro 13 landscape, left half | ≈ 680 × 1032 | Classic Split View half; just under the column width |
| `win-pro-13-top` | Pro 13 portrait, top half | ≈ 1032 × 683 | Wide and short: the tray squeezes the waveform hardest |

On iPadOS 18 (the oldest the app runs on) Split View is still the older ⅓ · ½ · ⅔ split, plus a 320 pt Slide Over;
those sizes are covered by the tiles above. Screenshots are of the whole screen (`simctl io … screenshot` can't take a
window), so they show where the window sits. Capture only the screens marked *windows* in the screen list.

Beyond the stills, once per pass: resize a window live with the tray open (drag its corner) and check that nothing
jumps, the tray keeps its page and the waveform stays in view; and rotate the iPad with a tile up.

The "Spool …" simulators aren't Xcode defaults; `scripts/layout/prepare.sh` creates them when they're missing.

## Running it

1. Build for the simulator:
   ```bash
   xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim build
   ```
2. Get one group of devices ready (`phones`, `duo` or `ipads`; the windows pass uses the iPads). This boots them,
   installs the build, grants the mic (so no permission prompt), switches on dark mode (new simulators start in light
   mode) and sets a 9:41 status bar. Shut the last group down first:
   ```bash
   xcrun simctl shutdown all
   ```
   ```bash
   scripts/layout/prepare.sh ipads
   ```
3. On each full-screen device, capture the screens below into `build/screenshots/<folder>/<NN-name>.png`:
   ```bash
   scripts/layout/capture.sh <udid> <folder>
   ```
   It relaunches Spool once per screen with `SPOOL_LAYOUT_SCREEN=<NN-name>` set, which opens that page in DEBUG builds
   (`App/Model/LayoutScreen.swift`), then screenshots it. Pass `--display 1` (closed) or `--display 3` (open) on the
   Duo, in the matching posture; the screen that's off comes out black. A few screens can be named after the folder to
   redo just those.

   **Windows can't be captured this way**: a relaunch drops a tile and Slide Over and comes back full screen. Set the
   tile with the iOS Simulator tool, then move between the five *windows* screens by tapping the tabs, with
   `xcrun simctl io <udid> screenshot build/screenshots/<folder>/<NN-name>.png` after each. Each simulator needs
   access granted once in Desktop's simulator panel, and at most 4 panels can be attached at a time.
4. Build the side-by-side sheets in `build/screenshots/compare/<group>/` (phones, duo, ipads, windows); each shot
   is scaled by its size in points, so the sheets show true relative sizes:
   ```bash
   python3 scripts/layout/compare.py
   ```

`build/` is gitignored, so the screenshots stay local.

## Screens

Every screen on phones, the Duo and iPads; the ones marked *windows* in the windows pass too.

| File | How to get there | Windows |
|---|---|---|
| `01-home` | Launch (drawer closed) | windows |
| `02-tape` | TAPE tab | windows |
| `03-mode-loop` | MODE tab → LOOP | |
| `04-mode-slice` | MODE → SLICE | |
| `05-mode-grain` | MODE → GRAIN | |
| `06-fx` | FX tab | windows |
| `07-lfo` | LFO tab | |
| `08-mix-mixer` | MIX tab → MIXER | windows |
| `09-mix-eq` | MIX → EQ | windows |
| `10-mix-delay` | MIX → DELAY | |
| `11-mix-reverb` | MIX → REVERB | |
| `12-mix-clock` | MIX → metronome button | |

When a page or a tab is added, add a row here.

## What to look for

- **Cut-off rows:** a row of knobs sliced by the bottom of the drawer looks broken rather than scrollable. The drawer
  scrolls, but its last row should either fit or be clearly below the fold.
- **Header squeeze:** the project name button gives way first on narrow screens (on the SE it shrinks to just the
  folder icon).
- **Tab bars:** on 375 pt wide screens the MIX tabs (MIXER · EQ · DELAY · REVERB · clock) are the tightest.
- **Window controls:** in a window narrower than the column (about 750 pt), the window's three dots sit at its top
  left, where the header starts; the header should start after them, with no overlap.
- **Short windows:** the Duo open, iPad landscape and top-half tiles have the least height; check that the waveform
  stays usable above the half tray, and the tall tray (MIX) doesn't push its controls off.
- **The column on wide screens:** the 720 pt column is centred; the tray and tab bar should line up with its edges,
  with plain background beside them.
- **Lopsided safe areas:** on the closed Duo nothing should sit under the right-hand strip; on the iPad 9th gen there's
  no bottom inset, so the tab bar must still look right without the home indicator's space.
- Tracks are empty in this pass, so it checks layout, not waveforms. Light mode isn't covered.

## Findings, 2026-12-17

The reference device and the 18 Pro Max fit every screen. On smaller phones nothing overlaps, but:
- Project name: squashed on everything narrower than a Pro Max ("UNT…" on the 17, "U…" on the 17e, folder icon only on
  the SE).
- 17 and 17e: the last row is cut off on TAPE, MIXER and REVERB / DELAY.
- SE: most pages scroll below the fold. The EQ's knobs were hidden until the EQ got its own tab (it no longer has a
  header row); now only their labels are clipped.
- 13 mini: not captured yet (simulator access hadn't been granted).

## Findings, 2026-12-18 (full pass: phones, Duo, iPads, windows)

Fixed since the first look:
- Tab bar: on iPad and the Duo it spanned the whole screen while the tray stopped at the column; it now lines up with
  the tray.
- Window controls: in narrow windows the three dots covered the SPOOL logo. Where they're over the header
  (`CornerInsetReader`, the corner-adapted safe area), the logo is hidden and the dots take its place; the header keeps
  clear of them, so the buttons on the right never slide under.

Nothing overlaps anywhere and every screen is reachable. What doesn't fit without scrolling is all about **height**:
- Short screens (SE 667, Duo open 669, Pro 13 top half 683, Duo closed 678, iPad mini landscape 744): with the tray up,
  TAPE's RECORDING row, the mixer's PAN row and the EQ's band knobs sit below the fold. The Duo open and the top half
  are the worst: wide enough for a lot more, but the waveform and tray split ~670 pt.
  Accepted (2026-12-18): the panel scrolls, so this isn't treated as a bug.
- 13 mini, 17e: the mixer's DRIVE labels are cut; otherwise like the 17.
- Project name: "UNT…" or folder icon only below a Pro Max width, in narrow windows too.

Width is fine at every size, from Slide Over (375) to the Pro 13 in landscape. On wide screens the 720 pt column leaves
about a third of the screen empty (Pro 13 landscape, Duo open).

The 13 mini renders at 375 × 812 pt, scaled down to its 1080 px screen; `compare.py` reads it at 2.88 px/pt.
