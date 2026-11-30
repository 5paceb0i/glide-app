#!/bin/zsh
# Usage: scripts/build.sh [build|test] [Debug|Release]
set -o pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
ACTION=${1:-build}; CONFIG=${2:-Release}
xcodegen generate --quiet
xcodebuild -project Glide.xcodeproj -scheme Glide -configuration "$CONFIG" -derivedDataPath build $ACTION 2>&1 \
  | grep -E "^/.*(error|warning): |\*\* .* \*\*|Executed [0-9]+ test|Test Case .* failed" | sort -u

# Builds re-sign with the release identity when it exists, so a development build is the same
# app to macOS as the installed one: Screen Recording, camera and microphone stay granted.
SELF_SIGNED="Glide Self-Signed"
APP=build/Build/Products/$CONFIG/Glide.app
if [[ ( $ACTION == build || $ACTION == test ) && -d $APP ]] && security find-identity -v -p codesigning | grep -q "\"$SELF_SIGNED\""; then
    scripts/sign-app.sh "$APP" "$SELF_SIGNED" --keep-entitlements >/dev/null 2>&1 && echo "Signed $APP with \"$SELF_SIGNED\"" || echo "error: re-signing $APP failed"
fi
