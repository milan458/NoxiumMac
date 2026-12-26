#!/usr/bin/env bash
# Uses "Send to NoxiumVault" the way Finder does, on the sandboxed app, and checks that the file is sealed.
# Run scripts/test-build.sh first. It replaces /Applications/NoxiumVault.app, so it only runs on test machines.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${CI:-}" == "true" ]] || { echo "error: this replaces /Applications/NoxiumVault.app, so it only runs in CI" >&2; exit 1; }
INSTALLED="/Applications/NoxiumVault.app"
INBOX="$HOME/Library/Containers/com.milansharma.noxium.mac/Data/Library/Application Support/Noxium/Inbox"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
FILES="$HOME/service-test"
WORK="$(mktemp -d)"
trap 'pkill -x NoxiumVault || true; rm -rf "$INBOX" "$FILES"' EXIT

rm -rf "$INSTALLED"
ditto build/dmg/NoxiumVault.app "$INSTALLED"
"$LSREGISTER" -u "$PWD/build/derived/Build/Products/Release/NoxiumVault.app" 2>/dev/null || true
"$LSREGISTER" -u "$PWD/build/dmg/NoxiumVault.app" 2>/dev/null || true
"$LSREGISTER" -f "$INSTALLED"
/System/Library/CoreServices/pbs -flush
/System/Library/CoreServices/pbs -update

# Sealing only needs a public key, so any 32 bytes stand in for a vault.
mkdir -p "$INBOX" "$FILES/folder"
head -c 32 /dev/urandom > "$INBOX/public"
echo one > "$FILES/one.txt"
echo two > "$FILES/folder/two.txt"

cat > "$WORK/send.swift" <<'SWIFT'
import AppKit
let board = NSPasteboard(name: .init("NoxiumServiceTest"))
board.clearContents()
board.writeObjects(CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) as NSURL })
exit(NSPerformService("Send to NoxiumVault", board) ? 0 : 1)
SWIFT
swiftc -o "$WORK/send" "$WORK/send.swift"
# The app isn't running, so this also checks that macOS opens it.
"$WORK/send" "$FILES/one.txt" "$FILES/folder" || { echo "error: macOS doesn't offer Send to NoxiumVault" >&2; exit 1; }
sealed() { find "$INBOX" -name '*.envelope' | wc -l | tr -d ' '; }
for _ in $(seq 20); do [[ "$(sealed)" == 2 ]] && break; sleep 1; done
screencapture -x build/shots/21-send-to-noxium.png || true
[[ "$(sealed)" == 2 ]] || { echo "error: $(sealed) of 2 files were sealed" >&2; exit 1; }
[[ -f "$FILES/one.txt" && -f "$FILES/folder/two.txt" ]] || { echo "error: an original is gone" >&2; exit 1; }
echo "Send to NoxiumVault sealed both files"
