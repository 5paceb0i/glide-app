# Glide

Native macOS screen recorder with auto-zoom, a re-drawn smoothed cursor and motion blur.
Records the raw screen (no cursor) + a host-clock event log, then renders deterministically.
See `docs/SPEC.md` for the full spec and milestones.

## Build

```sh
brew install xcodegen           # once
scripts/build.sh build Release  # generates Glide.xcodeproj, builds everything into build/
scripts/build.sh test Debug     # unit tests
```

`scripts/build.sh` uses `/Applications/Xcode.app` via `DEVELOPER_DIR`, so `xcode-select` doesn't need changing.
Signing uses the Apple Development certificate (team U5TQP4NBP3) so macOS permissions survive rebuilds.

## Try the renderer without recording

```sh
B=build/Build/Products/Release
$B/glide-fixture out/fixture.glide [--audio] [--webcam]  # synthetic 2880×1800 VFR project (+ beep/tone tracks, fake webcam)
$B/glide-render out/fixture.glide --plan                 # print zoom segments
$B/glide-render out/fixture.glide --out out/fixture.mp4  # 1080p60 H.264
$B/glide-render out/fixture.glide --stills 1.85,3.2,6 --out-dir out/stills   # lossless PNG frames
$B/glide-render out/fixture.glide --out out/4k.mp4 --preset 4k --codec hevc --set maxZoom=2.5
$B/glide-render out/fixture.glide --speed 2 --out out/fast.mp4               # clip speed (audio keeps its pitch)
```

## A/V sync test

```sh
$B/glide-sync make out/sync.mp4      # white flash + 1 kHz beep every second, exactly aligned
# Record in Glide (system audio / mic / webcam on) while playing out/sync.mp4 in QuickTime Player, then:
$B/glide-sync analyze ~/Movies/Glide/<recording>.glide   # offsets of each audio track and the webcam vs the screen
$B/glide-sync analyze out/export.mp4                      # beeps vs flashes in an exported video
```

## App

`open build/Build/Products/Release/Glide.app`: grant Screen Recording + Accessibility, press Record,
stop with ⌘⇧2 (or the menu bar item). Projects are saved to `~/Movies/Glide/*.glide` and open in the editor:

- live preview (space = play/pause), click/drag the ruler to scrub
- timeline: drag trim handles; drag zoom blocks to move, drag their edges to resize, double-click the zoom lane to add one,
  select one to change its level / follow-cursor / position (or ⌫ to delete); ⌘Z / ⇧⌘Z undo/redo
- click the clip to change its speed (1.1×–3×); audio tracks show as a waveform, with volume/mute in the side panel
- toolbar toggles before recording: system audio (on), microphone, camera (hold for the device list)
- **Export…** (⌘E) to a file, or **Copy Video** (⇧⌘C) to render and copy the MP4 to the clipboard

Edits live in `edits.json` inside the project; `glide-render` honours them (and `--trim a,b`).
**Open Project…** (⌘O) opens any `.glide` folder, including the fixture.

## Releasing

Glide ships as a DMG on [GitHub Releases](https://github.com/5paceb0i/glide-app/releases) and updates
itself with [Sparkle](https://sparkle-project.org). It isn't signed with an Apple Developer ID, so on first launch
macOS blocks it: open **System Settings › Privacy & Security** and click **Open Anyway** (once per install;
updates don't ask again).

One-time setup, on the Mac you release from:

- `scripts/make-signing-cert.sh` creates the **Glide Self-Signed** certificate every release is signed with, so
  updates keep the same identity and macOS permissions stay granted. Back it up (Keychain Access › My Certificates
  › Export); a new one means users grant permissions again.
- The Sparkle update key is already in your login keychain (public half in `Config/Glide-Info.plist`). Back it up
  with `build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-key.txt` and keep that file
  private: without it you can't ship updates to existing installs.

Each release:

```sh
scripts/release.sh 0.2      # bumps the version, builds dist/release/Glide-0.2.dmg and appcast.xml
```

then commit and tag `v0.2`, and publish a GitHub release for that tag with both files attached. Installed copies
pick it up within a day, or straight away with **Glide › Check for Updates…**.

For a local test of the install experience without releasing: `scripts/package.sh --quarantine`.

The download page lives in `site/` and is published to https://5paceb0i.github.io/glide-app/ by
`.github/workflows/pages.yml` whenever `site/` changes on `main`. Its Download button always fetches the newest
release's DMG, so it needs no edits per release.

## Layout

- `Sources/GlideCore/Model`: manifest, event log, `RenderSettings`, project I/O
- `Sources/GlideCore/Planner`: cursor smoothing, activity segmentation, camera springs (240 Hz tracks)
- `Sources/GlideCore/Render`: Metal renderer (shader source in `Shaders.swift`), VFR source reader
- `Sources/GlideCore/Export`: AVAssetWriter export, color tagging
- `Sources/GlideCore/Capture`: ScreenCaptureKit (+ system audio), mic/webcam capture, CGEvent tap, cursor sprites, recording session
- `Sources/GlideCore/Analysis`: A/V sync measurement (used by `glide-sync`)
