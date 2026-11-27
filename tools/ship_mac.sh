#!/bin/bash
# ship_mac.sh — archive the Mac app, export it signed, notarize + staple when a Developer ID is available,
# and produce dist/FlightMap-mac.zip. Falls back to an Apple Development-signed build if Developer ID
# export is refused (then the Mac needs a one-time right-click > Open).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
set -a; source "$HOME/.hermes/secrets/asc/asc.env"; set +a
AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
STAMP="$(date +%Y%m%d%H%M)"
WORK="$ROOT/build-ship-mac"
DIST="$ROOT/dist"
mkdir -p "$WORK" "$DIST"
cd "$ROOT"
xcodegen generate --quiet
echo "[$(date +%H:%M:%S)] archive"
xcodebuild -project FlightMap.xcodeproj -scheme FlightMapMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$WORK/FlightMapMac.xcarchive" -allowProvisioningUpdates "${AUTH[@]}" \
  DEVELOPMENT_TEAM="$ASC_TEAM_ID" CURRENT_PROJECT_VERSION="$STAMP" archive > "$WORK/archive.log" 2>&1 \
  || { grep -E "error:" "$WORK/archive.log" | sort -u | head -20; echo "ARCHIVE FAILED"; exit 1; }

export_with() {
  local method="$1"
  cat > "$WORK/ExportOptions-$method.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>$method</string>
<key>teamID</key><string>$ASC_TEAM_ID</string>
<key>signingStyle</key><string>automatic</string>
</dict></plist>
EOF
  rm -rf "$WORK/export-$method"
  PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive -archivePath "$WORK/FlightMapMac.xcarchive" \
    -exportPath "$WORK/export-$method" -exportOptionsPlist "$WORK/ExportOptions-$method.plist" \
    -allowProvisioningUpdates "${AUTH[@]}" > "$WORK/export-$method.log" 2>&1
}

# Developer ID signing only works through the Xcode account (cloud signing); the API key gets "Cloud signing permission error".
export_with_xcode_account() {
  rm -rf "$WORK/export-$1"
  PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive -archivePath "$WORK/FlightMapMac.xcarchive" \
    -exportPath "$WORK/export-$1" -exportOptionsPlist "$WORK/ExportOptions-$1.plist" -allowProvisioningUpdates > "$WORK/export-$1.log" 2>&1
}
MODE=""
echo "[$(date +%H:%M:%S)] export developer-id"
export_with developer-id >/dev/null 2>&1 || true   # writes the options plist
if export_with_xcode_account developer-id; then MODE="developer-id"; else
  echo "developer-id export refused:"; grep -iE "error|cannot|no signing|certificate|not permitted|permission" "$WORK/export-developer-id.log" | sort -u | head -8
  echo "[$(date +%H:%M:%S)] export debugging (Apple Development)"
  export_with debugging || { grep -iE "error" "$WORK/export-debugging.log" | sort -u | head; echo "EXPORT FAILED"; exit 1; }
  MODE="debugging"
fi
APP="$WORK/export-$MODE/Flight Map.app"
codesign --verify --deep --strict "$APP"
codesign -dv "$APP" 2>&1 | grep -E "Authority=|TeamIdentifier" | head -3

ZIP="$DIST/FlightMap-mac.zip"
rm -f "$ZIP"
if [ "$MODE" = "developer-id" ]; then
  echo "[$(date +%H:%M:%S)] notarize"
  ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
  xcrun notarytool submit "$WORK/notarize.zip" --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait --timeout 20m | tee "$WORK/notary.log"
  grep -q "status: Accepted" "$WORK/notary.log" || { echo "NOTARIZATION NOT ACCEPTED"; exit 1; }
  xcrun stapler staple "$APP"
  spctl -a -vvv -t execute "$APP" 2>&1 | head -3
fi
ditto -c -k --keepParent "$APP" "$ZIP"
echo "MODE=$MODE"
echo "ZIP=$ZIP ($(du -h "$ZIP" | cut -f1))"
