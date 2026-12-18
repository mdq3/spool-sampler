#!/bin/zsh
# Gets a group of layout devices ready (see docs/LAYOUT_TESTING.md): creates any missing simulator, boots it,
# installs the simulator build of Spool, grants the mic, sets dark mode and a clean status bar.
#
#   scripts/layout/prepare.sh [phones|duo|ipads]    (default: phones)
#
# One group at a time: the Mac only has memory for a few booted simulators, so shut the last group down first
# (xcrun simctl shutdown all).
# Build first: xcodebuild -project Spool.xcodeproj -scheme Spool -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim build
set -e
cd "${0:A:h}/../.."
APP=build/sim/Build/Products/Debug-iphonesimulator/Spool.app
[[ -d $APP ]] || { echo "No simulator build at $APP: build it first"; exit 1; }
BID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" $APP/Info.plist)
T=com.apple.CoreSimulator.SimDeviceType

# name | device type
case ${1:-phones} in
  phones) DEVICES=(
    "Spool SE 3|$T.iPhone-SE-3rd-generation"
    "Spool 13 mini|$T.iPhone-13-mini"
    "iPhone 17e|$T.iPhone-17e"
    "iPhone 17|$T.iPhone-17"
    "iPhone 15 Pro Max|$T.iPhone-15-Pro-Max"
    "iPhone 18 Pro Max|$T.iPhone-18-Pro-Max"
  ) ;;
  duo) DEVICES=(
    "iPhone Duo|$T.iPhone-Duo"
  ) ;;
  ipads) DEVICES=(
    "iPad mini (A17 Pro)|$T.iPad-mini-A17-Pro"
    "iPad (A16)|$T.iPad-A16"
    "Spool iPad 9th gen|$T.iPad-9th-generation"
    "iPad Pro 13-inch (M5)|$T.iPad-Pro-13-inch-M5-12GB"
  ) ;;
  *) echo "usage: $0 [phones|duo|ipads]"; exit 1 ;;
esac

# The newest installed runtime that runs a device type (the iPhone Duo has a runtime of its own).
runtime_for() {
  xcrun simctl list runtimes -j | python3 -c '
import json, sys
t = sys.argv[1]
rs = [r["identifier"] for r in json.load(sys.stdin)["runtimes"]
      if r.get("isAvailable") and any(d["identifier"] == t for d in r.get("supportedDeviceTypes", []))]
print(rs[-1] if rs else "")' $1
}

for entry in $DEVICES; do
  name=${entry%%|*}; type=${entry##*|}
  udid=$(xcrun simctl list devices available | grep -F "    $name (" | head -1 | grep -oE '[0-9A-F-]{36}' || true)
  if [[ -z $udid ]]; then
    runtime=$(runtime_for $type)
    [[ -n $runtime ]] || { echo "No installed runtime runs $name: add one in Xcode > Settings > Components"; continue; }
    udid=$(xcrun simctl create "$name" "$type" "$runtime")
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
