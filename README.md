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
$B/glide-fixture out/fixture.glide                       # synthetic 2880×1800 VFR project
$B/glide-render out/fixture.glide --plan                 # print zoom segments
$B/glide-render out/fixture.glide --out out/fixture.mp4  # 1080p60 H.264
$B/glide-render out/fixture.glide --stills 1.85,3.2,6 --out-dir out/stills   # lossless PNG frames
$B/glide-render out/fixture.glide --out out/4k.mp4 --preset 4k --codec hevc --set maxZoom=2.5
```

## App

`open build/Build/Products/Release/Glide.app`: grant Screen Recording + Accessibility, press Record,
stop with ⌘⇧2 (or the menu bar item). Projects are saved to `~/Movies/Glide/*.glide` and open in the editor:

- live preview (space = play/pause), click/drag the ruler to scrub
- timeline: drag trim handles; drag zoom blocks to move, drag their edges to resize, double-click the zoom lane to add one,
  select one to change its level / follow-cursor / position (or ⌫ to delete); ⌘Z / ⇧⌘Z undo/redo
- **Export…** (⌘E) to a file, or **Copy Video** (⇧⌘C) to render and copy the MP4 to the clipboard

Edits live in `edits.json` inside the project; `glide-render` honours them (and `--trim a,b`).
**Open Project…** (⌘O) opens any `.glide` folder, including the fixture.

## Layout

- `Sources/GlideCore/Model`: manifest, event log, `RenderSettings`, project I/O
- `Sources/GlideCore/Planner`: cursor smoothing, activity segmentation, camera springs (240 Hz tracks)
- `Sources/GlideCore/Render`: Metal renderer (shader source in `Shaders.swift`), VFR source reader
- `Sources/GlideCore/Export`: AVAssetWriter export, color tagging
- `Sources/GlideCore/Capture`: ScreenCaptureKit, CGEvent tap, cursor sprites, recording session
