#!/bin/bash
# Signs a built Glide.app with one identity, inside out (Sparkle's helpers first, then the
# frameworks, then the app). No --deep: Sparkle's Downloader service keeps its own entitlements.
#
# Usage: scripts/sign-app.sh <Glide.app> <identity> [--keep-entitlements]
#   --keep-entitlements  keep the app's own entitlements (development builds: lets the debugger attach)
set -euo pipefail
APP=$1; IDENTITY=$2; KEEP=${3:-}

sign() { codesign --force --sign "$IDENTITY" --timestamp=none "$@"; }
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
sign "$SPARKLE/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
sign "$SPARKLE/Autoupdate"
sign "$SPARKLE/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP/Contents/Frameworks/GlideCore.framework"
if [[ $KEEP == --keep-entitlements ]]; then
    sign --preserve-metadata=entitlements "$APP"
else
    sign "$APP"   # no entitlements (drops the development build's debugger one)
fi
codesign --verify --deep --strict "$APP"
