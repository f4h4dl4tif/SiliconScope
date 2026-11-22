#!/bin/bash
# Builds SiliconScope.app (with the widget extension) into ./build
#   ./build.sh            release build
#   CONFIG=debug ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

# SwiftUI macros (@State, @Observable) need the full Xcode toolchain, not just the Command Line Tools.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CONFIG=${CONFIG:-release}
swift build -c "$CONFIG" --arch arm64
BIN=$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)

ICON=Resources/AppIcon.icns
if [ ! -f "$ICON" ]; then
  TMP=$(mktemp -d)
  swift Tools/make-icon.swift "$TMP/icon.png"
  SET="$TMP/AppIcon.iconset"; mkdir "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$ICON"
  rm -rf "$TMP"
fi

APP=build/SiliconScope.app
APPEX="$APP/Contents/PlugIns/SiliconScopeWidget.appex"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS"

cp "$BIN/SiliconScope" "$APP/Contents/MacOS/SiliconScope"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
cp "$BIN/SiliconScopeWidget" "$APPEX/Contents/MacOS/SiliconScopeWidget"
cp Resources/Widget-Info.plist "$APPEX/Contents/Info.plist"

# Sign inside-out: the extension (sandboxed, with its entitlements) first, then the app.
# SIGN_ID can be a Developer ID ("Developer ID Application: …"); defaults to ad-hoc for local builds.
SIGN_ID=${SIGN_ID:--}
RUNTIME=()
[ "$SIGN_ID" != "-" ] && RUNTIME=(--options runtime --timestamp)
codesign --force ${RUNTIME[@]+"${RUNTIME[@]}"} --sign "$SIGN_ID" --entitlements Resources/Widget.entitlements "$APPEX"
codesign --force ${RUNTIME[@]+"${RUNTIME[@]}"} --sign "$SIGN_ID" "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $(pwd)/$APP"
echo "Run:     open \"$APP\""
echo "Install: cp -R \"$APP\" /Applications/"
