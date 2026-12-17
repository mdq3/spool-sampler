# Third-party code (vendored)

## Signalsmith Stretch

Pitch-preserving time stretch / pitch shift, used by `TapeStretch` (KEEP PITCH in Loop mode).

- Source: https://github.com/Signalsmith-Audio/signalsmith-stretch (`main`, version 1.3.2), downloaded 2026-12-17
- File: `signalsmith-stretch.h`
- Licence: MIT, © 2022 Geraint Luff / Signalsmith Audio Ltd. See `LICENSE-signalsmith-stretch.txt`.
- **One local change**, marked `Spool:`: `configure()` reserves `bands/2 + 1` peaks instead of `bands/2`, because
  `findPeaks()` (on the audio thread) can find `ceil(bands/2)` of them and must never allocate.

## Signalsmith Linear

The FFT / STFT that Signalsmith Stretch is built on.

- Source: https://github.com/Signalsmith-Audio/linear (`main`), downloaded 2026-12-17
- Files: `signalsmith-linear/stft.h`, `signalsmith-linear/fft.h`, `signalsmith-linear/platform/fft-accelerate.h`
  (unmodified; the package defines `SIGNALSMITH_USE_ACCELERATE`, so the FFT runs on Apple's vDSP)
- Licence: MIT, © 2025 Signalsmith Audio. See `signalsmith-linear/LICENSE.txt`.

Both notices are shown in iOS Settings › Apps › Spool › Acknowledgements
(`App/Resources/Settings.bundle/Acknowledgements.plist`). Update that file if either library is added, upgraded or
removed. Keep the licence headers and files intact.
