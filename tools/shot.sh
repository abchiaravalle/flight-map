#!/bin/bash
# shot.sh <name> [ipad] [app args...] — install the last Debug build on this app's own simulator, launch with args,
# wait, screenshot to ~/.hermes/state/flightmap/shots/<name>.png, then quit the app.
set -uo pipefail
cd "$(dirname "$0")/.."
STATE="$HOME/.hermes/state/flightmap"; source "$STATE/sim.env"
SIMCTL=/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl
NAME="${1:?name}"; shift
DEV="$SIM"
if [ "${1:-}" = ipad ]; then DEV="$IPAD"; shift; fi
OUT="$STATE/shots"; mkdir -p "$OUT"
APP="build-sim/Build/Products/Debug-iphonesimulator/FlightMap.app"
BID=studio.amplifi.apps.flightmap
$SIMCTL boot "$DEV" 2>/dev/null
$SIMCTL bootstatus "$DEV" -b > /dev/null 2>&1
$SIMCTL ui "$DEV" appearance dark > /dev/null 2>&1
$SIMCTL status_bar "$DEV" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 > /dev/null 2>&1
$SIMCTL install "$DEV" "$APP"
$SIMCTL terminate "$DEV" $BID > /dev/null 2>&1
LOG="$OUT/$NAME.log"; rm -f "$LOG"
$SIMCTL launch --stdout="$LOG" --stderr=/dev/null "$DEV" $BID -uiTest YES -fmLog YES "$@" > /dev/null
sleep "${WAIT:-8}"
$SIMCTL io "$DEV" screenshot "$OUT/$NAME.png" > /dev/null 2>&1
[ "${KEEP:-0}" = 1 ] || $SIMCTL terminate "$DEV" $BID > /dev/null 2>&1
echo "$OUT/$NAME.png"
