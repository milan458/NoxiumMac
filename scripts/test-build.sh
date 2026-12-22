#!/usr/bin/env bash
# Builds build/Noxium.dmg for trying the app before Apple signing is set up.
#
# It is signed only to itself, not with an Apple certificate. macOS blocks the first launch until
# it's allowed in System Settings, and Touch ID is off. Releases for customers use release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="build/dmg/Noxium.app"
rm -rf build/dmg build/Noxium.dmg && mkdir -p build/dmg

xcodebuild build -project Noxium.xcodeproj -scheme Noxium -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/derived \
    -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
ditto build/derived/Build/Products/Release/Noxium.app "$APP"
codesign --force --sign - --options runtime --entitlements Config/TestBuild.entitlements "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
lipo -archs "$APP/Contents/MacOS/Noxium"

ln -s /Applications build/dmg/Applications
hdiutil create -volname Noxium -srcfolder build/dmg -ov -format UDZO build/Noxium.dmg

# Open it from the disk image, as a person would, and make sure it stays open in its sandbox.
MOUNT="$(mktemp -d)"
hdiutil attach build/Noxium.dmg -mountpoint "$MOUNT" -nobrowse -readonly
open "$MOUNT/Noxium.app" --args -hidesFromCapture NO
sleep 8
mkdir -p build/shots
screencapture -x build/shots/20-from-disk-image.png || true
pgrep -x Noxium >/dev/null || { echo "error: the app closed after opening" >&2; exit 1; }
[[ -d "$HOME/Library/Containers/com.milansharma.noxium.mac/Data/Library/Application Support/Noxium" ]] || { echo "error: the app isn't using its sandbox" >&2; exit 1; }
pkill -x Noxium
sleep 1
hdiutil detach "$MOUNT" -force
