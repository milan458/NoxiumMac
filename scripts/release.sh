#!/usr/bin/env bash
# Signed, notarised, stapled build/NoxiumVault.app and build/NoxiumVault.dmg.
#
# Needs a "Developer ID Application" identity in the keychain, plus:
#   PROFILE_PATH    the Developer ID provisioning profile for com.milansharma.noxium.mac
#   NOTARY_KEY_PATH (.p8), NOTARY_KEY_ID, NOTARY_ISSUER_ID   an App Store Connect API key
#   UPDATE_KEY_PATH   the private update key (docs/SIGNING.md)
#   UPDATE_URL        where NoxiumVault.dmg will be downloaded from
# Also writes build/appcast.xml, the signed update feed.
# Optional: VERSION, BUILD_NUMBER.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${PROFILE_PATH:?}" "${NOTARY_KEY_PATH:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}" "${UPDATE_KEY_PATH:?}" "${UPDATE_URL:?}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
TEAM="6DJM927Z95"
BUNDLE_ID="com.milansharma.noxium.mac"
APP="build/NoxiumVault.app"
DMG="build/NoxiumVault.dmg"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
rm -rf build && mkdir -p build

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }
fail() { echo "error: $*" >&2; exit 1; }

# The profile: right app, right kind, still valid. A wrong one only shows up later as a Touch ID failure.
security cms -D -i "$PROFILE_PATH" -o "$WORK/profile.plist"
PROFILE_NAME="$(plist "$WORK/profile.plist" Name)"
PROFILE_UUID="$(plist "$WORK/profile.plist" UUID)"
PROFILE_APP="$(plist "$WORK/profile.plist" Entitlements:com.apple.application-identifier)"
[[ "$PROFILE_APP" == "$TEAM.$BUNDLE_ID" ]] || fail "the profile is for '$PROFILE_APP', not $TEAM.$BUNDLE_ID"
[[ "$(plist "$WORK/profile.plist" ProvisionsAllDevices)" == "true" ]] || fail "this is not a Developer ID profile"
echo "Profile: $PROFILE_NAME, expires $(plist "$WORK/profile.plist" ExpirationDate)"
for dir in "$HOME/Library/MobileDevice/Provisioning Profiles" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    mkdir -p "$dir"
    cp "$PROFILE_PATH" "$dir/$PROFILE_UUID.provisionprofile"
done

# iCloud is added only when the profile allows this app's own container, because macOS won't open an app that
# claims more than its profile does.
CONTAINER="iCloud.com.milansharma.noxium.mac"
ENTITLEMENTS="$PWD/build/Noxium.entitlements"
cp Config/Noxium.entitlements "$ENTITLEMENTS"
HAS_ICLOUD=false
if plist "$WORK/profile.plist" Entitlements:com.apple.developer.icloud-container-identifiers | grep -qx " *$CONTAINER"; then
    HAS_ICLOUD=true
    for step in "icloud-container-identifiers array" "icloud-container-identifiers:0 string $CONTAINER" \
        "icloud-services array" "icloud-services:0 string CloudKit" "icloud-container-environment string Production"; do
        /usr/libexec/PlistBuddy -c "Add :com.apple.developer.$step" "$ENTITLEMENTS"
    done
fi
echo "iCloud: $HAS_ICLOUD"

UPDATE_PUBLIC_KEY="$(swift scripts/update-public-key.swift "$UPDATE_KEY_PATH")"
scripts/make-project.sh
xcodebuild archive -project Noxium.xcodeproj -scheme Noxium -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$WORK/Noxium.xcarchive" \
    -derivedDataPath build/derived -onlyUsePackageVersionsFromResolvedFile NOXIUM_UPDATE_KEY="$UPDATE_PUBLIC_KEY" \
    NOXIUM_PROFILE="$PROFILE_NAME" NOXIUM_ENTITLEMENTS="$ENTITLEMENTS" MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
ditto "$WORK/Noxium.xcarchive/Products/Applications/NoxiumVault.app" "$APP"

# Xcode signs Sparkle but not the helpers inside it, and Apple won't notarise those. Sign it all again.
codesign -d --entitlements - --xml "$APP" > "$WORK/entitlements.plist"
scripts/sign-app.sh "$APP" "Developer ID Application" "$WORK/entitlements.plist" --timestamp

# What was really signed, read back from the app.
codesign --verify --strict --deep --verbose=2 "$APP"
[[ -f "$APP/Contents/embedded.provisionprofile" ]] || fail "no provisioning profile in the app"
codesign -d --entitlements - --xml "$APP" > "$WORK/entitlements.plist"
[[ "$(plist "$WORK/entitlements.plist" keychain-access-groups:0)" == "$TEAM.$BUNDLE_ID" ]] || fail "keychain access group missing: Touch ID would fail"
[[ "$(plist "$WORK/entitlements.plist" com.apple.security.app-sandbox)" == "true" ]] || fail "the sandbox is off"
[[ "$(plist "$WORK/entitlements.plist" com.apple.security.get-task-allow)" != "true" ]] || fail "debugging is allowed"
[[ "$(plist "$APP/Contents/Info.plist" SUPublicEDKey)" == "$UPDATE_PUBLIC_KEY" ]] || fail "the app has the wrong update key"
[[ "$(plist "$APP/Contents/Info.plist" SUFeedURL)" == https://* ]] || fail "the update feed must use https"
[[ "$(plist "$WORK/entitlements.plist" com.apple.security.cs.disable-library-validation)" != "true" ]] || fail "library validation is off"
if grep -q "aps-environment" "$WORK/entitlements.plist"; then fail "the Mac app must not have push"; fi
# Its own container and nothing else: never the iPhone app's.
CONTAINERS="$(python3 -c 'import plistlib,sys; print(*plistlib.load(open(sys.argv[1], "rb")).get("com.apple.developer.icloud-container-identifiers", []))' "$WORK/entitlements.plist")"
if $HAS_ICLOUD; then
    [[ "$CONTAINERS" == "$CONTAINER" ]] || fail "the app has the wrong iCloud containers: $CONTAINERS"
    [[ "$(plist "$WORK/entitlements.plist" com.apple.developer.icloud-container-environment)" == "Production" ]] || fail "iCloud must use Production"
else
    ! grep -q "icloud" "$WORK/entitlements.plist" || fail "the app has iCloud but its profile doesn't"
fi

notarize() {
    local auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    local result id status
    result="$(xcrun notarytool submit "$1" "${auth[@]}" --wait --output-format json)"
    id="$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("id", ""))' <<<"$result")"
    status="$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("status", ""))' <<<"$result")"
    if [[ "$status" != "Accepted" ]]; then
        xcrun notarytool log "$id" "${auth[@]}" >&2 || true
        fail "notarisation of $1: $status"
    fi
}

ditto -c -k --keepParent "$APP" "$WORK/NoxiumVault.zip"
notarize "$WORK/NoxiumVault.zip"
xcrun stapler staple "$APP"

mkdir "$WORK/dmg"
ditto "$APP" "$WORK/dmg/NoxiumVault.app"
ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -volname NoxiumVault -srcfolder "$WORK/dmg" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "Developer ID Application" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

spctl --assess --type open --context context:primary-signature --verbose "$DMG"
spctl --assess --type execute --verbose "$APP"
SIGN_UPDATE="$(find build/derived/SourcePackages/artifacts -type f -name sign_update -not -path '*old_dsa*' | head -1)"
scripts/make-feed.sh "$SIGN_UPDATE" "$UPDATE_KEY_PATH" "$DMG" "$UPDATE_URL" "$VERSION" "$BUILD_NUMBER" build/appcast.xml
echo "Built $DMG and its update feed"
