#!/usr/bin/env bash
# Builds build/NoxiumVault.dmg for trying the app before Apple signing is set up.
#
# It is signed only to itself, not with an Apple certificate. macOS blocks the first launch until
# it's allowed in System Settings, and Touch ID and updates are off. Releases for customers use release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_NUMBER="${BUILD_NUMBER:-1}"
APP="build/dmg/NoxiumVault.app"
rm -rf build/dmg build/NoxiumVault.dmg && mkdir -p build/dmg

xcodebuild build -project Noxium.xcodeproj -scheme Noxium -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/derived \
    -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
ditto build/derived/Build/Products/Release/NoxiumVault.app "$APP"
scripts/sign-app.sh "$APP" - Config/TestBuild.entitlements
lipo -archs "$APP/Contents/MacOS/NoxiumVault"

ln -s /Applications build/dmg/Applications
hdiutil create -volname NoxiumVault -srcfolder build/dmg -ov -format UDZO build/NoxiumVault.dmg

# Open it from the disk image, as a person would, and make sure it stays open in its sandbox.
MOUNT="$(mktemp -d)"
hdiutil attach build/NoxiumVault.dmg -mountpoint "$MOUNT" -nobrowse -readonly
open "$MOUNT/NoxiumVault.app" --args -hidesFromCapture NO
sleep 8
mkdir -p build/shots
screencapture -x build/shots/20-from-disk-image.png || true
pgrep -x NoxiumVault >/dev/null || { echo "error: the app closed after opening" >&2; exit 1; }
[[ -d "$HOME/Library/Containers/com.milansharma.noxium.mac/Data/Library/Application Support/Noxium" ]] || { echo "error: the app isn't using its sandbox" >&2; exit 1; }
pkill -x NoxiumVault
sleep 1
hdiutil detach "$MOUNT" -force
