#!/bin/bash
# build.sh [tests|ios|ipad|mac] — headless builds on this Mac, own simulators. Prints errors only.
set -euo pipefail
cd "$(dirname "$0")/.."
STATE="$HOME/.hermes/state/flightmap"; mkdir -p "$STATE"
SIMCTL=/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl
if [ ! -f "$STATE/sim.env" ]; then
  SIM=$($SIMCTL create "FlightMap iPhone 17 Pro" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro)
  IPAD=$($SIMCTL create "FlightMap iPad Pro 13" "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB" 2>/dev/null \
      || $SIMCTL create "FlightMap iPad Pro 13" "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4-8GB")
  printf 'SIM=%s\nIPAD=%s\n' "$SIM" "$IPAD" > "$STATE/sim.env"
fi
source "$STATE/sim.env"
WHAT="${1:-tests}"
xcodegen generate --quiet
R=0
filter() { grep -E "error:|warning: .*(deprecated|never used|unreachable|Sendable|isolat)" "$1" | sed 's|.*/flight-map/||' | sort -u | head -40 || true; }
case "$WHAT" in
  tests)
    if xcodebuild -project FlightMap.xcodeproj -scheme FlightCoreTests -destination 'platform=macOS' -derivedDataPath build-tests test > build-tests.log 2>&1; then echo "TESTS OK"; else echo "TESTS FAILED"; R=1; fi
    grep -E "error:|failed|Executed [0-9]+ test" build-tests.log | sed 's|.*/flight-map/||' | sort -u | tail -30 || true ;;
  ios|ipad)
    DEST=$([ "$WHAT" = ipad ] && echo "$IPAD" || echo "$SIM")
    if xcodebuild -project FlightMap.xcodeproj -scheme FlightMap -configuration Debug -destination "id=$DEST" -derivedDataPath build-sim build > build-sim.log 2>&1; then echo "iOS BUILD OK"; else echo "iOS BUILD FAILED"; R=1; fi
    filter build-sim.log ;;
  ui)
    if xcodebuild -project FlightMap.xcodeproj -scheme FlightMap -destination "id=$SIM" -derivedDataPath build-ui test > build-ui.log 2>&1; then echo "UI TESTS OK"; else echo "UI TESTS FAILED"; R=1; fi
    grep -E "error:|Test Case .*(passed|failed)|Executed" build-ui.log | sed 's|.*/flight-map/||' | sort -u | tail -20 ;;
  mac)
    if xcodebuild -project FlightMap.xcodeproj -scheme FlightMapMac -configuration Debug -destination 'platform=macOS' -derivedDataPath build-mac build > build-mac.log 2>&1; then echo "MAC BUILD OK"; else echo "MAC BUILD FAILED"; R=1; fi
    filter build-mac.log ;;
esac
exit $R
