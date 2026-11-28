#!/bin/bash
# Prepares a release: bumps the version, builds and signs the DMG, and writes the Sparkle update
# feed (appcast.xml) signed with your update key (in the login keychain, from Sparkle's
# generate_keys). Publishing stays a manual step: see the instructions printed at the end.
#
# Usage: scripts/release.sh <version>      e.g. scripts/release.sh 0.2
#
# Release notes: write release-notes/<version>.md (Markdown) first. They're shown in the app's
# "A new version of Glide is available" window, and are the text for the GitHub release.
#
# Output: dist/release/Glide.dmg and dist/release/appcast.xml
# The DMG is always named Glide.dmg so .../releases/latest/download/Glide.dmg (the website's
# download link) always points at the newest version.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "Usage: scripts/release.sh <version>  (e.g. 0.2 or 1.0.1)"; exit 2; }

NOTES="release-notes/$VERSION.md"
[[ -s "$NOTES" ]] || { echo "Write the release notes first: $NOTES (Markdown, shown in the update window)."; exit 2; }

REPO="5paceb0i/glide-app"
TOOLS=build/SourcePackages/artifacts/sparkle/Sparkle/bin

# Version: what people see (CFBundleShortVersionString) and a build number that only goes up,
# which is what Sparkle compares to decide whether an update is newer.
BUILD=$(( $(sed -n 's/^ *CURRENT_PROJECT_VERSION: "\([0-9]*\)"/\1/p' project.yml) + 1 ))
sed -i '' "s/^\( *MARKETING_VERSION: \)\".*\"/\1\"$VERSION\"/" project.yml
sed -i '' "s/^\( *CURRENT_PROJECT_VERSION: \)\".*\"/\1\"$BUILD\"/" project.yml
echo "Version $VERSION (build $BUILD)"

scripts/package.sh --require-identity

rm -rf dist/release && mkdir -p dist/release
mv "dist/Glide-$VERSION.dmg" dist/release/Glide.dmg
cp "$NOTES" dist/release/Glide.md   # same name as the DMG: generate_appcast picks it up
"$TOOLS/generate_appcast" \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
    --full-release-notes-url "https://github.com/$REPO/releases/tag/v$VERSION" \
    --link "https://github.com/$REPO" \
    --maximum-deltas 0 \
    --embed-release-notes \
    dist/release
rm -rf dist/release/old_updates dist/release/Glide.md

cat <<EOF

Ready in dist/release:
  Glide.dmg
  appcast.xml

To publish:
  1. Commit the version bump and tag it:
       git add project.yml "$NOTES" && git commit -m "Release $VERSION" && git tag v$VERSION && git push && git push --tags
  2. On https://github.com/$REPO/releases/new choose tag v$VERSION, paste $NOTES as the
     description, attach BOTH files above, and publish it (not as a pre-release or draft).
Installed copies find it within a day, or straight away with Glide › Check for Updates….
EOF
