#!/bin/bash
# mac_capture.sh <name> [app args...] — launch the Debug Mac app in the test harness (no Dock icon, window behind
# everything, never focused), capture ONLY its own window by pid + window id, then quit it.
# Out: ~/.hermes/state/flightmap/mac/<name>.png
set -uo pipefail
cd "$(dirname "$0")/.."
NAME="${1:?name}"; shift || true
OUT="${OUT:-$HOME/.hermes/state/flightmap/mac}"; mkdir -p "$OUT"
[ -x /tmp/fm_wins ] || swiftc -O tools/wins.swift -o /tmp/fm_wins
BIN="build-mac/Build/Products/Debug/Flight Map.app/Contents/MacOS/Flight Map"
pkill -f "build-mac/Build/Products/Debug/Flight Map.app" 2>/dev/null; sleep 0.5
"$BIN" -fmHarness YES -fmLog YES "$@" > "$OUT/$NAME.log" 2>&1 &
PID=$!
sleep "${WAIT:-12}"
WID=$(/tmp/fm_wins "$PID" | awk '{print $1; exit}')
if [ -z "$WID" ]; then echo "NO WINDOW"; kill $PID 2>/dev/null; exit 1; fi
cua-driver call get_window_state "{\"pid\": $PID, \"window_id\": $WID, \"screenshot_out_file\": \"$OUT/$NAME.png\", \"max_elements\": 1}" > /tmp/fm_cap.json 2>&1
if [ "${KEEP:-0}" = 1 ]; then echo "PID=$PID WID=$WID"; else kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null; fi
[ -f "$OUT/$NAME.png" ] && echo "$OUT/$NAME.png" || { echo "CAPTURE FAILED"; head -c 600 /tmp/fm_cap.json; }
