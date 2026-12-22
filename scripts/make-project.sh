#!/usr/bin/env bash
# Makes Noxium.xcodeproj from project.yml. Needs XcodeGen (brew install xcodegen).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
# Build with the same dependency versions the tests ran against.
RESOLVED="Noxium.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$RESOLVED"
cp Packages/NoxiumKit/Package.resolved "$RESOLVED/"
