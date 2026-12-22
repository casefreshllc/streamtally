#!/bin/bash
# Builds StreamTally.app (Apple Silicon and Intel) and dist/StreamTally-<version>.dmg.
# GitHub runs this on every push. On a Mac with Xcode: bash scripts/build_app.sh
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$(tr -d '[:space:]' < VERSION)"
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"

rm -rf build dist
APP="build/dmg/StreamTally.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist
cp "$BIN/StreamTally" "$APP/Contents/MacOS/"
cp packaging/AppIcon.icns "$APP/Contents/Resources/"
sed "s/__VERSION__/$VERSION/g" packaging/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
lipo -info "$APP/Contents/MacOS/StreamTally"
codesign --force --sign - "$APP"          # Apple Silicon only runs signed apps
codesign --verify --strict "$APP"
ln -s /Applications build/dmg/Applications
hdiutil create -volname StreamTally -srcfolder build/dmg -ov -format UDZO "dist/StreamTally-$VERSION.dmg"
