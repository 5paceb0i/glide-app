#!/bin/bash
# Packages Glide as an unsigned (ad-hoc signed) DMG, the way it would be distributed without an
# Apple Developer ID.
#
# Usage: scripts/package.sh [--quarantine]
#   --quarantine  marks the DMG as downloaded from the internet, so opening it goes through
#                 Gatekeeper exactly as it would for someone who downloaded it.
#
# Output: dist/Glide-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

QUARANTINE=0
[[ "${1:-}" == "--quarantine" ]] && QUARANTINE=1

scripts/build.sh build Release
APP_SRC=build/Build/Products/Release/Glide.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_SRC/Contents/Info.plist")

rm -rf dist && mkdir -p dist/stage
ditto "$APP_SRC" dist/stage/Glide.app

# Replace the development signature (team certificate, debugger entitlement) with an ad-hoc one:
# no identity, no entitlements. Apple Silicon refuses to run code with no signature at all.
codesign --force --deep --sign - --timestamp=none dist/stage/Glide.app
codesign --verify --deep --strict dist/stage/Glide.app
xattr -cr dist/stage/Glide.app

ln -s /Applications dist/stage/Applications
DMG="dist/Glide-$VERSION.dmg"
hdiutil create -quiet -volname "Glide" -srcfolder dist/stage -ov -format UDZO "$DMG"
rm -rf dist/stage

if [[ $QUARANTINE == 1 ]]; then
    xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$DMG"
fi

echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
[[ $QUARANTINE == 1 ]] && echo "Marked as downloaded: opening it goes through Gatekeeper."
