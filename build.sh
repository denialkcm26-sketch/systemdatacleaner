#!/bin/bash
# Builds "build/Safe Clean.app" — a universal app (Apple Silicon + Intel).
# Needs only Apple's free Command Line Tools (xcode-select --install).
#
# Optional environment variables:
#   VERSION        version shown in the app, e.g. 1.2.0 (default: the one in Info.plist)
#   BUILD_NUMBER   build number (default: 1)
#   SIGN_IDENTITY  e.g. "Developer ID Application: Your Name (TEAMID)" — without it the app is ad-hoc signed
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --sdk macosx --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install Apple's Command Line Tools first:"
  echo "    xcode-select --install"
  exit 1
fi

VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="build/Safe Clean.app"

rm -rf "$APP" build/obj build/AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for ARCH in arm64 x86_64; do
  echo "Compiling for ${ARCH}..."
  xcrun --sdk macosx swiftc -O -parse-as-library \
    -target "$ARCH-apple-macos13.0" \
    Sources/SafeClean.swift \
    -o "build/obj/SafeClean-$ARCH"
done
lipo -create build/obj/SafeClean-arm64 build/obj/SafeClean-x86_64 \
  -output "$APP/Contents/MacOS/SafeClean"

if [[ -f assets/AppIcon.png ]]; then
  echo "Making the app icon..."
  ICONSET=build/AppIcon.iconset
  mkdir -p "$ICONSET"
  for SIZE in 16 32 128 256 512; do
    sips -z $SIZE $SIZE assets/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
    DOUBLE=$((SIZE * 2))
    sips -z $DOUBLE $DOUBLE assets/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
else
  echo "assets/AppIcon.png not found — building without a custom icon."
fi

cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "Signing with: $SIGN_IDENTITY"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi

echo "Built: $(pwd)/$APP  (version $VERSION)"
