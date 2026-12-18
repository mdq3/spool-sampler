#!/bin/zsh
# Screenshots layout-validation screens on one simulator (see docs/LAYOUT_TESTING.md): for each screen, relaunches
# Spool straight onto it (SPOOL_LAYOUT_SCREEN, debug builds only) and saves build/screenshots/<folder>/<screen>.png.
#
#   scripts/layout/capture.sh <udid> <folder> [--display N] [--windows] [screen ...]
#
# No screens named: all of them (--windows: the ones the windows pass takes). --display picks the iPhone Duo's screen
# (1 outer, 3 inner). Set the device up first (prepare.sh, the Duo's posture, an iPad window's tile): a relaunch keeps
# the window where it was.
set -e
cd "${0:A:h}/../.."
udid=$1; folder=$2; shift 2
display=(); screens=()
ALL=(01-home 02-tape 03-mode-loop 04-mode-slice 05-mode-grain 06-fx 07-lfo 08-mix-mixer 09-mix-eq 10-mix-delay 11-mix-reverb 12-mix-clock)
WINDOWS=(01-home 02-tape 06-fx 08-mix-mixer 09-mix-eq)
while (( $# )); do
  case $1 in
    --display) display=(--display=$2); shift ;;
    --windows) screens=($WINDOWS) ;;
    *) screens+=($1) ;;
  esac
  shift
done
(( $#screens )) || screens=($ALL)
BID=com.mdq3.spool
mkdir -p build/screenshots/$folder
# The first launch after an install is slow: get it over with before the first screenshot.
xcrun simctl terminate $udid $BID 2>/dev/null || true
xcrun simctl launch $udid $BID >/dev/null
sleep 6
for screen in $screens; do
  xcrun simctl terminate $udid $BID 2>/dev/null || true
  SIMCTL_CHILD_SPOOL_LAYOUT_SCREEN=$screen xcrun simctl launch $udid $BID >/dev/null
  sleep 3 # launch, then the tray's spring
  xcrun simctl io $udid screenshot $display build/screenshots/$folder/$screen.png >/dev/null 2>&1
  echo "$folder/$screen"
done
