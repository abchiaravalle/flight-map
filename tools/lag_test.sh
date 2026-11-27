#!/bin/bash
# lag_test.sh <name> — record the simulator while LagGestureTests drags, flings and pinches the map, then measure
# frame by frame how far the cyan marker plane sits from the magenta ring MapKit draws at the same coordinate.
# Out: ~/.hermes/state/flightmap/lag/<name>.mov + <name>.json (+ worst frame PNG)
set -uo pipefail
cd "$(dirname "$0")/.."
STATE="$HOME/.hermes/state/flightmap"; source "$STATE/sim.env"
SIMCTL=/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl
NAME="${1:?name}"
OUT="$STATE/lag"; mkdir -p "$OUT"
rm -f "$OUT/$NAME.mov"
$SIMCTL boot "$SIM" 2>/dev/null; $SIMCTL bootstatus "$SIM" -b > /dev/null 2>&1
$SIMCTL ui "$SIM" appearance dark > /dev/null 2>&1
xcodegen generate --quiet
# Build first so recording only covers the test itself.
xcodebuild -project FlightMap.xcodeproj -scheme FlightMap -destination "id=$SIM" -derivedDataPath build-ui build-for-testing > build-lag.log 2>&1 \
  || { grep -E "error:" build-lag.log | head; echo "BUILD FAILED"; exit 1; }
$SIMCTL io "$SIM" recordVideo --codec=h264 --force "$OUT/$NAME.mov" > "$OUT/$NAME.rec.log" 2>&1 &
REC=$!
sleep 2
xcodebuild -project FlightMap.xcodeproj -scheme FlightMap -destination "id=$SIM" -derivedDataPath build-ui \
  -only-testing:FlightMapUITests/LagGestureTests test-without-building > build-lag-test.log 2>&1
T=$?
sleep 1
kill -INT $REC; wait $REC 2>/dev/null
$SIMCTL shutdown "$SIM" > /dev/null 2>&1
[ $T -eq 0 ] || { grep -E "error:|failed" build-lag-test.log | head -5; echo "GESTURE TEST FAILED"; }
~/.local/bin/uv run -q --with numpy --with pillow python3 tools/lag_measure.py "$OUT/$NAME.mov" "$OUT/$NAME"
