#!/bin/bash
# Packages Glide as a DMG for distribution without an Apple Developer ID.
#
# Signs with the "Glide Self-Signed" certificate (scripts/make-signing-cert.sh) when it exists,
# so every release keeps the same identity; otherwise falls back to an ad-hoc signature, which
# is fine for local testing but must not be released (updates and permissions break across
# versions). Gatekeeper treats both as unsigned: users click "Open Anyway" on first launch.
#
# Usage: scripts/package.sh [--quarantine] [--require-identity]
#   --quarantine        mark the DMG as downloaded, so opening it goes through Gatekeeper
#   --require-identity  fail instead of falling back to ad-hoc (used by scripts/release.sh)
#
# Output: dist/Glide-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

QUARANTINE=0; REQUIRE_IDENTITY=0
for arg in "$@"; do
    case "$arg" in
        --quarantine) QUARANTINE=1 ;;
        --require-identity) REQUIRE_IDENTITY=1 ;;
        *) echo "Unknown option: $arg"; exit 2 ;;
    esac
done

IDENTITY_NAME="Glide Self-Signed"
if security find-identity -v -p codesigning | grep -q "\"$IDENTITY_NAME\""; then
    IDENTITY="$IDENTITY_NAME"
elif [[ $REQUIRE_IDENTITY == 1 ]]; then
    echo "No \"$IDENTITY_NAME\" certificate. Run scripts/make-signing-cert.sh once first."; exit 1
else
    IDENTITY="-"
    echo "warning: no \"$IDENTITY_NAME\" certificate, signing ad-hoc (local testing only)."
fi

scripts/build.sh build Release
APP_SRC=build/Build/Products/Release/Glide.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_SRC/Contents/Info.plist")

rm -rf dist/stage && mkdir -p dist/stage
ditto "$APP_SRC" dist/stage/Glide.app
APP=dist/stage/Glide.app

# Replace the development signature, inside out (Sparkle's helpers first, then the frameworks,
# then the app). No --deep: Sparkle's Downloader service keeps its own entitlements.
sign() { codesign --force --sign "$IDENTITY" --timestamp=none "$@"; }
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPARKLE/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
sign "$SPARKLE/Autoupdate"
sign "$SPARKLE/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP/Contents/Frameworks/GlideCore.framework"
sign "$APP"   # the app itself: no entitlements (drops the development build's debugger one)
codesign --verify --deep --strict "$APP"
xattr -cr "$APP"

ln -s /Applications dist/stage/Applications
DMG="dist/Glide-$VERSION.dmg"
hdiutil create -quiet -volname "Glide" -srcfolder dist/stage -ov -format UDZO "$DMG"
rm -rf dist/stage

if [[ $QUARANTINE == 1 ]]; then
    xattr -w com.apple.quarantine "0081;$(printf %x "$(date +%s)");Safari;" "$DMG"
fi

echo "Built $DMG ($(du -h "$DMG" | cut -f1)), signed with: $([[ $IDENTITY == - ]] && echo ad-hoc || echo "$IDENTITY")"
[[ $QUARANTINE == 1 ]] && echo "Marked as downloaded: opening it goes through Gatekeeper."
exit 0
