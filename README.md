# Glide

A free, open-source screen recorder for macOS that makes your recordings look edited: it zooms in on
your clicks, smooths your cursor and adds motion blur, automatically.

![A recording made with Glide](site/media/hero.jpg)

**[Download Glide](https://github.com/5paceb0i/glide-app/releases/latest/download/Glide.dmg)** ·
[Website](https://5paceb0i.github.io/glide-app/) · Requires macOS 14 or later

## Features

- **Automatic zoom**: every click becomes a smooth zoom that eases back out. Move, resize or delete any zoom on the timeline.
- **Smooth cursor**: the cursor is redrawn on a spring so it glides, and can be made bigger.
- **Follow and motion blur**: while zoomed in, the view pans with your cursor, with real motion blur on fast moves.
- **Keystrokes on screen**: shortcuts you press show as keycaps.
- **Captions**: on-device speech recognition turns what you say into captions, with an `.srt` saved alongside each export.
- **Screen, window or area**: record a whole display, one window, or a rectangle you draw.
- **Camera and audio**: webcam bubble, system audio and microphone on separate tracks, levelled automatically.
- **Backgrounds**: wallpapers, mesh gradients or your own image, with padding, corners and shadow.
- **Editing**: trim, speed up (to 3×), crop, undo anything. Every setting stays editable.
- **Export**: MP4 up to 4K60 in H.264 or HEVC, or copy the video straight to the clipboard.
- **Private**: everything stays on your Mac. No account, no uploads, no tracking.

## Install

Open `Glide.dmg` and drag Glide to Applications. Glide isn't signed with an Apple Developer ID, so the first time
you open it macOS blocks it: go to **System Settings › Privacy & Security** and click **Open Anyway**. You only do
this once; after that Glide updates itself. [Step-by-step instructions](https://5paceb0i.github.io/glide-app/#install).

## Building from source

```sh
brew install xcodegen           # once
scripts/make-signing-cert.sh    # once: a local signing certificate, so permissions survive rebuilds
scripts/build.sh build Release  # generates Glide.xcodeproj, builds everything into build/
scripts/build.sh test Debug     # unit tests
open build/Build/Products/Release/Glide.app
```

`scripts/build.sh` uses `/Applications/Xcode.app` via `DEVELOPER_DIR`, so `xcode-select` doesn't need changing.
It signs the app with the **Glide Self-Signed** certificate when it exists, so Screen Recording and other
permissions stay granted between builds.

### How it works

Glide doesn't bake effects in while recording. It records the raw screen (without the cursor) plus a
host-clock log of mouse and keyboard events, and saves both in a `.glide` project folder
(`~/Movies/Glide/`). Zooms, the cursor, captions and everything else are planned from the event log and
rendered deterministically with Metal, so every edit (kept in `edits.json`) can be changed later.
See [`docs/SPEC.md`](docs/SPEC.md) for the full design.

### Try the renderer without recording

The command-line tools render projects without the app, recording or permissions:

```sh
B=build/Build/Products/Release
$B/glide-fixture out/fixture.glide [--audio] [--webcam]  # synthetic 2880×1800 VFR project (+ beep/tone tracks, fake webcam)
$B/glide-render out/fixture.glide --plan                 # print zoom segments
$B/glide-render out/fixture.glide --out out/fixture.mp4  # 1080p60 H.264
$B/glide-render out/fixture.glide --stills 1.85,3.2,6 --out-dir out/stills   # lossless PNG frames
$B/glide-render out/fixture.glide --out out/4k.mp4 --preset 4k --codec hevc --set maxZoom=2.5
$B/glide-render out/fixture.glide --speed 2 --out out/fast.mp4               # clip speed (audio keeps its pitch)
```

`glide-render` honours a project's `edits.json` (and `--trim a,b`). The app opens the fixture too (**Open Project…**, ⌘O).

### Layout

- `Sources/Glide`: the SwiftUI app: recording bar and area selection, editor, timeline, inspector tabs, export, updates
- `Sources/GlideCore/Model`: manifest, event log, `RenderSettings`, project I/O
- `Sources/GlideCore/Capture`: ScreenCaptureKit (+ system audio), mic/webcam capture, CGEvent tap, cursor sprites, recording session
- `Sources/GlideCore/Planner`: cursor smoothing, activity segmentation, camera springs (240 Hz tracks)
- `Sources/GlideCore/Render`: Metal renderer (shader source in `Shaders.swift`), VFR source reader
- `Sources/GlideCore/Captions`: on-device transcription and caption layout
- `Sources/GlideCore/Export`: AVAssetWriter export, color tagging
- `Sources/GlideCore/Analysis`: A/V sync measurement
- `Sources/glide-render`, `glide-fixture`, `glide-sync`: command-line tools
- `site/`: the website, published by `.github/workflows/pages.yml`

## More

- [`docs/SPEC.md`](docs/SPEC.md): design spec and milestones
- [`docs/RELEASING.md`](docs/RELEASING.md): signing, Sparkle keys and publishing a release
- [`docs/AV-SYNC.md`](docs/AV-SYNC.md): measuring audio/video sync
