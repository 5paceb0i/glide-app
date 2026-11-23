#!/bin/zsh
# Usage: scripts/build.sh [build|test] [Debug|Release]
set -o pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
ACTION=${1:-build}; CONFIG=${2:-Release}
xcodegen generate --quiet
xcodebuild -project Glide.xcodeproj -scheme Glide -configuration "$CONFIG" -derivedDataPath build $ACTION 2>&1 \
  | grep -E "^/.*(error|warning): |\*\* .* \*\*|Executed [0-9]+ test|Test Case .* failed" | sort -u
