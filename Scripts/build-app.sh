#!/bin/bash
# Build SlowScan.app from the Swift package.
#
#   Scripts/build-app.sh             # release build for this Mac's architecture
#   UNIVERSAL=1 Scripts/build-app.sh # arm64 + x86_64 universal binary
#   SIGN_ID="Developer ID Application: …" Scripts/build-app.sh   # sign with your identity
#
# The result is build/SlowScan.app. Drag it to /Applications if you like.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    swift build -c release --product SlowScan --arch arm64 --arch x86_64
    BIN_DIR=$(swift build -c release --product SlowScan --arch arm64 --arch x86_64 --show-bin-path)
else
    swift build -c release --product SlowScan
    BIN_DIR=$(swift build -c release --product SlowScan --show-bin-path)
fi

APP="build/SlowScan.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SlowScan" "$APP/Contents/MacOS/SlowScan"
cp Scripts/Info.plist "$APP/Contents/Info.plist"
cp Scripts/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

SIGN_ID="${SIGN_ID:--}"
if [[ "$SIGN_ID" == "-" ]]; then
    # Ad-hoc signature: fine for running on this Mac.
    codesign --force --sign - --entitlements Scripts/SlowScan.entitlements "$APP"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
        --entitlements Scripts/SlowScan.entitlements "$APP"
fi

echo "Built $APP"
echo "Run it with: open \"$APP\""
