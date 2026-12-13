# Spool

Spool is an iOS tape-loop sampler. Capture audio from the microphone (or resample the app's
own output), then reshape it with tape varispeed and braking, slice chopping, granular clouds,
filters, drive, delay and shimmer reverb.

There is no step sequencer. Rhythm comes from the loops themselves: slices fire as the tape
head crosses them, and LFOs locked to the tape loop pulse levels, filters, positions and almost
any other parameter. Slow the tape down and the whole groove slows with it.

Each of the four tracks is a fixed chain of devices that you page through with a grid of knobs,
with live modulation shown on every knob. The DSP engine is a real-time C++ core behind a small
C API, hosted by a SwiftUI app on AVAudioEngine.

See [docs/ROADMAP.md](docs/ROADMAP.md) for what is done and what is planned.

## Requirements

- macOS with Xcode 26 or later (Swift 6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- iOS 18.0 or later on the target device or simulator

## Build

The Xcode project is generated from `project.yml`. Generate it first, and again whenever you add
or remove files under `App/`:

```bash
xcodegen generate
```

Then build for the simulator:

```bash
xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'platform=iOS Simulator,name=iPhone 17' build
```

Or open `Spool.xcodeproj` in Xcode and run the **Spool** scheme.

## Test

The DSP core has offline tests that run on macOS, with no simulator needed:

```bash
cd Packages/SamplerCore && swift test
```

Run them after any change to the core.

## Deploy

### To your own device

1. Run `xcodegen generate` and open `Spool.xcodeproj` in Xcode.
2. Under **Signing & Capabilities** for the Spool target, select your development team. To make
   it permanent, change `DEVELOPMENT_TEAM` (and `PRODUCT_BUNDLE_IDENTIFIER` if needed) in
   `project.yml` and regenerate.
3. Connect your iPhone or iPad, select it as the run destination, and press Run.
4. Allow microphone access when prompted. Spool needs it to record.

The simulator works for UI work, but use a real device to judge audio latency and sound.

### To TestFlight / the App Store

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `project.yml`, then
   `xcodegen generate`.
2. In Xcode, select **Any iOS Device (arm64)** and choose **Product → Archive**.
3. In the Organizer, choose **Distribute App → App Store Connect** and upload.
4. Once processed, add the build to TestFlight or submit it for review in App Store Connect.
