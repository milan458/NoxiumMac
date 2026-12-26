#!/usr/bin/env bash
# make-feed.sh SIGN_UPDATE KEY_FILE DMG URL VERSION BUILD FEED
# Signs the DMG and writes a signed update feed that offers it.
set -euo pipefail
SIGN_UPDATE="$1"; KEY="$2"; DMG="$3"; URL="$4"; VERSION="$5"; BUILD="$6"; FEED="$7"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ && "$BUILD" =~ ^[0-9]+$ ]] || { echo "error: bad version '$VERSION' or build '$BUILD'" >&2; exit 1; }
SIGNATURE="$("$SIGN_UPDATE" --ed-key-file "$KEY" "$DMG")"
[[ "$SIGNATURE" == sparkle:edSignature=* ]] || { echo "error: couldn't sign the update: $SIGNATURE" >&2; exit 1; }
cat > "$FEED" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>NoxiumVault for Mac</title>
    <sparkle:bundleIdentifier>com.milansharma.noxium.mac</sparkle:bundleIdentifier>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="$URL" type="application/octet-stream" $SIGNATURE/>
    </item>
  </channel>
</rss>
XML
"$SIGN_UPDATE" --ed-key-file "$KEY" "$FEED"
"$SIGN_UPDATE" --verify --ed-key-file "$KEY" "$FEED"
