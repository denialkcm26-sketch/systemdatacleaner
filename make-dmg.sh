#!/bin/bash
# Builds the app and packs it into build/SafeClean-<version>.dmg
# with the classic "drag the app into Applications" window.
#
# For the styled window install create-dmg once:  brew install create-dmg
# Without it you still get a working DMG, just with a plain window.
#
# Optional, for a DMG that opens without warnings on other Macs (needs an Apple Developer account):
#   SIGN_IDENTITY, NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_PASSWORD (an app-specific password)
set -euo pipefail
cd "$(dirname "$0")"

bash ./build.sh

APP="build/Safe Clean.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
DMG="build/SafeClean-$VERSION.dmg"
SRC="build/dmg-src"

rm -rf "$SRC" "$DMG"
mkdir -p "$SRC"
cp -R "$APP" "$SRC/"

if command -v create-dmg >/dev/null 2>&1 && [[ -f assets/dmg-background.png ]]; then
  echo "Making a styled DMG..."
  # Combine the normal and Retina backgrounds into one image
  tiffutil -cathidpicheck assets/dmg-background.png "assets/dmg-background@2x.png" \
    -out build/dmg-background.tiff >/dev/null 2>&1 || cp assets/dmg-background.png build/dmg-background.tiff
  create-dmg \
    --volname "Safe Clean" \
    --background build/dmg-background.tiff \
    --window-pos 200 120 \
    --window-size 660 400 \
    --icon-size 128 \
    --text-size 13 \
    --icon "Safe Clean.app" 170 190 \
    --hide-extension "Safe Clean.app" \
    --app-drop-link 490 190 \
    "$DMG" "$SRC" || echo "create-dmg did not finish; making a plain DMG instead."
fi

if [[ ! -f "$DMG" ]]; then
  echo "Making a plain DMG..."
  ln -s /Applications "$SRC/Applications"
  hdiutil create -volname "Safe Clean" -srcfolder "$SRC" -ov -format UDZO "$DMG"
fi

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi

if [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_PASSWORD:-}" ]]; then
  echo "Sending to Apple for notarization (takes a few minutes)..."
  xcrun notarytool submit "$DMG" \
    --apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD" --wait
  xcrun stapler staple "$DMG"
fi

echo "DMG ready: $(pwd)/$DMG"
