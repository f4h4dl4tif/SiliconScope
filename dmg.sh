#!/bin/bash
# Builds an Apple Silicon-only SiliconScope.app and packs it into dist/SiliconScope-<version>-AppleSilicon.dmg
#   ./dmg.sh                 ad-hoc signed (local / testing)
#   SIGN_ID="Developer ID Application: Name (TEAMID)" ./dmg.sh   then notarize the DMG (see README)
set -euo pipefail
cd "$(dirname "$0")"

./build.sh
APP=build/SiliconScope.app
ARCHS=$(lipo -archs "$APP/Contents/MacOS/SiliconScope")
[ "$ARCHS" = "arm64" ] || { echo "Expected arm64-only binary, got: $ARCHS"; exit 1; }
[ -d "$APP/Contents/PlugIns/SiliconScopeWidget.appex" ] || { echo "Widget extension missing"; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "Installer/How to Install.txt" "$STAGE/"

mkdir -p dist
OUT="dist/SiliconScope-$VERSION-AppleSilicon.dmg"
rm -f "$OUT"
hdiutil create -volname "SiliconScope" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$OUT" >/dev/null
codesign --force --sign "${SIGN_ID:--}" "$OUT"
echo "Created $(pwd)/$OUT ($(du -h "$OUT" | cut -f1))"
