#!/usr/bin/env bash
# Runs the app's tests on a Mac and saves a screenshot of each screen in build/shots.
set -euo pipefail
cd "$(dirname "$0")/.."
SHOTS="$PWD/build/shots"
rm -rf "$SHOTS" && mkdir -p "$SHOTS"

(
    while true; do
        for request in "$SHOTS"/*.request; do
            [[ -e "$request" ]] || continue
            screencapture -x "${request%.request}.png" || true
            rm -f "$request"
        done
        sleep 0.2
    done
) &
CAMERA=$!
trap 'kill $CAMERA 2>/dev/null || true' EXIT

TEST_RUNNER_SHOTS="$SHOTS" xcodebuild test -project Noxium.xcodeproj -scheme Noxium \
    -destination 'platform=macOS' -onlyUsePackageVersionsFromResolvedFile \
    -resultBundlePath build/tests.xcresult CODE_SIGNING_ALLOWED=NO
