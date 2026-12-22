#!/usr/bin/env bash
# Makes Noxium.xcodeproj from project.yml. Needs XcodeGen (brew install xcodegen).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
# Build with the same dependency versions the tests ran against.
RESOLVED="Noxium.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$RESOLVED"
python3 - Packages/NoxiumKit/Package.resolved Config/Sparkle.resolved "$RESOLVED/Package.resolved" <<'PY'
import json, sys
core, sparkle, out = sys.argv[1:]
resolved = json.load(open(core))
resolved["pins"].append(json.load(open(sparkle)))
resolved.pop("originHash", None)
json.dump(resolved, open(out, "w"), indent=2)
PY
