#!/usr/bin/env bash
# sign-app.sh APP IDENTITY ENTITLEMENTS [codesign options]
# Signs the app from the inside out: Sparkle's helpers, Sparkle, then the app. Not --deep, which breaks
# the helpers' own permissions.
set -euo pipefail
APP="$1"; IDENTITY="$2"; ENTITLEMENTS="$3"; shift 3
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign() { codesign --force --sign "$IDENTITY" --options runtime "$@"; }
sign "$@" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign "$@" --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$@" "$SPARKLE/Versions/B/Autoupdate"
sign "$@" "$SPARKLE/Versions/B/Updater.app"
sign "$@" "$SPARKLE"
sign "$@" --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
