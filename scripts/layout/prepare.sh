#!/bin/zsh
# Gets the baseline layout devices ready (see docs/LAYOUT_TESTING.md): creates any missing simulator, boots it,
# installs the simulator build of Spool, grants the mic, sets dark mode and a clean status bar.
# Build first: xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim build
set -e
cd "${0:A:h}/../.."
APP=build/sim/Build/Products/Debug-iphonesimulator/Spool.app
[[ -d $APP ]] || { echo "No simulator build at $APP: build it first"; exit 1; }
BID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" $APP/Info.plist)
RUNTIME=$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]*' | tail -1)

# name | device type
DEVICES=(
  "Spool SE 3|com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation"
  "Spool 13 mini|com.apple.CoreSimulator.SimDeviceType.iPhone-13-mini"
  "iPhone 17e|com.apple.CoreSimulator.SimDeviceType.iPhone-17e"
  "iPhone 17|com.apple.CoreSimulator.SimDeviceType.iPhone-17"
  "iPhone 15 Pro Max|com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro-Max"
  "iPhone 18 Pro Max|com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max"
)

for entry in $DEVICES; do
  name=${entry%%|*}; type=${entry##*|}
  udid=$(xcrun simctl list devices available | grep -F "    $name (" | head -1 | grep -oE '[0-9A-F-]{36}' || true)
  if [[ -z $udid ]]; then
    udid=$(xcrun simctl create "$name" "$type" "$RUNTIME")
    echo "created $name"
  fi
  xcrun simctl boot $udid 2>/dev/null || true
  xcrun simctl bootstatus $udid -b >/dev/null
  xcrun simctl install $udid $APP
  xcrun simctl privacy $udid grant microphone $BID
  xcrun simctl ui $udid appearance dark
  xcrun simctl status_bar $udid override --time 9:41 --batteryState charged --batteryLevel 100 2>/dev/null || true
  echo "$name  $udid"
done
