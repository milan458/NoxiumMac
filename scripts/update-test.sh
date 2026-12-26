#!/usr/bin/env bash
# Updates a real copy of the app from build 1 to build 2, from a feed on this Mac, with a key made for
# this run. Run scripts/test-build.sh first. It replaces /Applications/Noxium.app, so it only runs on
# test machines.
# Build 1 is named Noxium, as the app was up to 1.2.0, so this also covers updating across the rename.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${CI:-}" == "true" ]] || { echo "error: this replaces /Applications/Noxium.app, so it only runs in CI" >&2; exit 1; }
ID="com.milansharma.noxium.mac"
INSTALLED="/Applications/Noxium.app"
SIGN_UPDATE="$(find build/derived/SourcePackages/artifacts -type f -name sign_update -not -path '*old_dsa*' | head -1)"
WORK="$(mktemp -d)"
mkdir "$WORK/site"
openssl rand -base64 32 > "$WORK/key"
PUBLIC="$(swift scripts/update-public-key.swift "$WORK/key")"

python3 -u -m http.server 8123 --bind 127.0.0.1 --directory "$WORK/site" > "$WORK/requests" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true; pkill -x Noxium || true; pkill -x NoxiumVault || true' EXIT

# make BUILD NAME: the test build, pointed at this feed, with that build number and app name.
make() {
    local app="$WORK/$1/$2.app" plist
    ditto build/dmg/NoxiumVault.app "$app"
    plist="$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $1" -c "Set :SUPublicEDKey $PUBLIC" \
        -c "Set :SUFeedURL http://127.0.0.1:8123/appcast.xml" -c "Add :SUAutomaticallyUpdate bool true" \
        -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" "$plist"
    if [[ "$2" != NoxiumVault ]]; then
        mv "$app/Contents/MacOS/NoxiumVault" "$app/Contents/MacOS/$2"
        /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $2" -c "Set :CFBundleName $2" -c "Set :CFBundleDisplayName $2" "$plist"
    fi
    scripts/sign-app.sh "$app" - Config/TestBuild.entitlements 2>/dev/null
}
installed() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INSTALLED/Contents/Info.plist" 2>/dev/null || true; }
fetched() { grep -c "GET /$1" "$WORK/requests" || true; }
# run FILE: opens the app, lets it find and download FILE, then quits it, which is when it installs.
run() {
    defaults delete "$ID" SULastCheckTime 2>/dev/null || true
    open "$INSTALLED"
    for _ in $(seq 40); do [[ "$(fetched "$1")" -gt 0 ]] && break; sleep 1; done
    [[ "$(fetched "$1")" -gt 0 ]] || { cat "$WORK/requests"; echo "error: the app didn't download $1" >&2; exit 1; }
    sleep 12
    pkill -x Noxium
}

make 1 Noxium
make 2 NoxiumVault
rm -rf "$INSTALLED"
ditto "$WORK/1/Noxium.app" "$INSTALLED"
hdiutil create -quiet -volname NoxiumVault -srcfolder "$WORK/2" -format UDZO "$WORK/site/good.dmg"

echo "An update that was changed after signing"
cp "$WORK/site/good.dmg" "$WORK/site/bad.dmg"
scripts/make-feed.sh "$SIGN_UPDATE" "$WORK/key" "$WORK/site/bad.dmg" http://127.0.0.1:8123/bad.dmg 0.9.1 2 "$WORK/site/appcast.xml"
printf 'X' | dd of="$WORK/site/bad.dmg" bs=1 seek=100000 conv=notrunc 2>/dev/null
run bad.dmg
sleep 10
[[ "$(installed)" == 1 ]] || { echo "error: a tampered update was installed" >&2; exit 1; }
echo "Refused, as it should be"

echo "A good update"
scripts/make-feed.sh "$SIGN_UPDATE" "$WORK/key" "$WORK/site/good.dmg" http://127.0.0.1:8123/good.dmg 0.9.1 2 "$WORK/site/appcast.xml"
run good.dmg
for _ in $(seq 40); do [[ "$(installed)" == 2 ]] && break; sleep 1; done
[[ "$(installed)" == 2 ]] || { cat "$WORK/requests"; log show --last 3m --style compact --predicate 'process CONTAINS "Noxium" OR process CONTAINS "Autoupdate" OR subsystem CONTAINS "Sparkle"' | grep -i -E "sparkle|autoupdate|error" | tail -40; echo "error: the update wasn't installed" >&2; exit 1; }
codesign --verify --strict --deep "$INSTALLED"
open "$INSTALLED"
sleep 5
pgrep -x NoxiumVault > /dev/null || { echo "error: the updated app doesn't open" >&2; exit 1; }
echo "Updated from Noxium build 1 to NoxiumVault build 2"
