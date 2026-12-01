# Releasing Glide

Glide ships as a DMG on [GitHub Releases](https://github.com/5paceb0i/glide-app/releases) and updates
itself with [Sparkle](https://sparkle-project.org). It isn't signed with an Apple Developer ID, so on first launch
macOS blocks it: open **System Settings › Privacy & Security** and click **Open Anyway** (once per install;
updates don't ask again).

## One-time setup

On the Mac you release from:

- `scripts/make-signing-cert.sh` creates the **Glide Self-Signed** certificate every build and release is signed
  with, so updates keep the same identity and macOS permissions stay granted. Back it up (Keychain Access ›
  My Certificates › Export); a new one means users grant permissions again.
- The Sparkle update key is in your login keychain (public half in `Config/Glide-Info.plist`). Back it up
  with `build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-key.txt` and keep that file
  private: without it you can't ship updates to existing installs.

## Each release

1. Write the notes in `release-notes/<version>.md` (Markdown; shown in the update window).
2. Build:

   ```sh
   scripts/release.sh 0.4      # bumps the version, builds dist/release/Glide.dmg and appcast.xml
   ```

   The DMG is always named `Glide.dmg`, so `…/releases/latest/download/Glide.dmg` (the website's Download
   button) always points at the newest one.
3. Commit, tag `v0.4` and push.
4. Publish a GitHub release for that tag with **both** `Glide.dmg` and `appcast.xml` attached.

Installed copies pick it up within a day, or straight away with **Glide › Check for Updates…**.

For a local test of the install experience without releasing: `scripts/package.sh --quarantine`.

## Website

The download page lives in `site/` and is published to https://5paceb0i.github.io/glide-app/ by
`.github/workflows/pages.yml` whenever `site/` changes on `main`. It needs no edits per release.
