# Glide: Native macOS screen recorder with auto-zoom & motion blur

> Original spec (provided by the user). Build milestone by milestone; stop for review after each.

## Implementation notes / deviations (M1)

- Shaders are compiled at runtime from `Shaders.swift` (no metallib bundle lookup), so the framework works from CLI tools too.
- Motion blur accumulates the N sub-samples inside one fragment-shader loop (float registers) instead of an rgba16Float accumulation texture: same result, one pass.
- `blurSamples` is an upper bound (default 32, spec said 12). Per frame the renderer uses 1 sample when nothing moves, else enough for ≤ ~0.75 px spacing. 12 showed visible ghosting in fast zooms, and the cost difference is negligible because export is encoder-bound.
- Minification uses Catmull-Rom on the two nearest mip levels, blended ("tri-cubic"), not plain trilinear.
- Colour: all pixel buffers are tagged BT.709 so VideoToolbox only applies the Y'CbCr matrix (no transfer remap); blending is in linear light; output is sRGB-encoded with ±1 LSB dither.
- 4K60 export runs ~0.9× real time on an M3 Pro, limited by the hardware encoder (GPU wait ≈ 0). 1080p60 runs ~3.3×.

## Implementation notes (M2)

- `edits.json`: `trimStart`/`trimEnd` and `zooms` (nil = automatic). The first edit of a zoom turns the automatic list into an explicit one; "Reset to Automatic Zooms" returns to automatic.
- Live preview = the export `Renderer` drawing into an MTKView, fed by `PlayerFrameSource` (AVPlayer + AVPlayerItemVideoOutput). `glide-render --preview-stills` checks that path matches export (it differs only by dither noise, ~51 dB PSNR).
- Added to M2 at the user's request: **clip speed** (1×–2× in 0.1 steps, 2.5×, 3×; `edits.speed`). Click the clip on the timeline (inspector) or right-click it (Speed menu). Zoom times are stored in recording time, so zooms stay on the moments they frame. The camera/cursor are planned on the sped-up timeline (events × 1/speed), so lead-in, hold, merge gap, springs, ripple life and the shutter are all in *output* seconds: automatic zooms re-time (and merge more) as speed rises instead of becoming frantic. The ruler and transport timecodes show output time.
- Added to M2 at the user's request: **Copy Video to Clipboard** renders to `<project>/exports/<name>.mp4` and puts the file on the pasteboard (as Finder does). An unchanged project reuses the last export.

## Implementation notes (M3)

- Recording sources are toggled in the toolbar (system audio on by default; mic and camera off, with device menus). Mic/camera ask for permission when turned on.
- **System audio**: ScreenCaptureKit on the same stream as the screen, `excludesCurrentProcessAudio`. **Mic / webcam**: AVCaptureSession; sample times are converted from the session's `synchronizationClock` to the host clock.
- Audio is stored as 48 kHz stereo 16-bit CAF (`system-audio.caf`, `mic.caf`), each buffer **placed by its timestamp** (gaps → silence, overlaps trimmed, ≤ 10 ms tolerance), so device clock drift and dropouts can't accumulate. The webcam is H.264 `webcam.mov` with its real frame times. `manifest.audio` / `manifest.webcam` give each file's start on the recording timeline.
- Preview plays an AVComposition (screen + audio) at the clip speed with the spectral time-pitch algorithm; the webcam is decoded on demand by `StreamingFrameSource`, following the main player's clock (a second AVPlayer drifted after speed changes and dropped to keyframes above 2×). Export reads the trimmed, time-scaled mix with `AVAssetReaderAudioMixOutput` (pitch kept) into AAC 48 kHz.
- Volumes are per project (`edits.volumes`), undoable. Webcam look (position, shape, size, mirror, shrink while zoomed) is in `RenderSettings`; the shader draws it last as an SDF bubble with a shadow.
- `glide-sync make` / `analyze` is the A/V sync test (a flash+beep video instead of a clap: it also measures system audio and the webcam). Checked on synthetic data: export at 1× is sample-exact; at 2× beep onsets land within ~10 ms (time-stretch smear, < 1 frame).

## Implementation notes (M4)

- **Recording bar** (user request, first M4 item): Glide opens to a floating bar at the bottom of the screen: Display / Window mode, system audio / mic / camera toggles (hold for devices), close. Display mode covers every display with a translucent green overlay and a Start Recording button; Window mode puts that overlay on the window under the pointer (clicking the overlay outside the button brings that app forward). The bar and overlays belong to Glide, so they are never captured; while recording the bar becomes Stop + elapsed time. ⌘N / "New Recording" opens it; ⌘R records immediately with the last target; the Dock icon brings back the editor. The editor opens after a recording.
- **Window recording** captures the window's display exactly like a display recording (`excludingApplications: [Glide]`) and crops to the window with `sourceRect`. Any filter that names the window (desktop-independent window, or display-including-windows) makes macOS badge the window's title bar as shared, and the badge ends up in the recording. Trade-off: a window dragged over the recorded one is visible (the recorded app is brought to the front at start). Its frame is polled at 30 Hz: the crop follows moves, and a resize is fit into the fixed video size (aspect kept, centered); input events are mapped with the same transform. Clicks/scrolls outside the window are dropped; pointer moves just outside are kept so the cursor slides out under the content mask. The transparent rounded corners (~11 pt) are masked in the shader to show the background. `manifest.source` records what was captured.
- **Capture rate** follows the display's refresh rate (`NSScreen.maximumFramesPerSecond`), capped at 60 because exports are at most 60 fps; stored in `manifest.fps`.
- **Screen encoding** is constant quality (HEVC, `AVVideoQualityKey` 0.85) instead of a bitrate: with variable frame rate a bitrate target is spread over the expected frame rate, so the few frames a static window produces were starved (1× terminal text smeared at ~0.5 Mbit/s).
- **Upscale sharpening**: when the source is enlarged (zoom, or a 1× non-Retina source), the shader adds contrast-adaptive sharpening scaled by the enlargement (`sharpenUpscaled`, default 0.8).
- **Keystroke overlay** (Keys tab): key presses are labelled at record time only for shortcuts (⌘/⌃/⌥ combinations, layout-aware base key) and named keys (↩ ⌫ ⎋ ⇥ arrows, F-keys); plain typing is never stored. The renderer shows the latest label as realistic Mac keycaps (Magic Keyboard style: graded face, darker skirt, shadow; modifier/named keys wide with symbol top-right and name bottom-left; light or dark) near the bottom (or top) of the canvas: pops in, holds 1.1 s of output time after the last press, fades out; repeats count up ("⌘Z ×3"), a new key replaces the pill instantly. Options: shortcuts only / also named keys, position, dark/light, size.
- **Backgrounds**: 20 grainy mesh gradients (base colour + up to 4 gaussian glows blended in sRGB + static film grain at 1080p-pixel size), picked from a swatch grid. The keystroke pill is anchored to the canvas edge, not the recording.
- **Display choice**: any display; nil target = the display under the pointer.

## 0. Goal & philosophy

A Screen Studio–quality recorder for macOS. Quality beats feature count.

**Core principle: nothing is baked in at record time.** We record:
1. the raw screen **without the cursor**, at native Retina resolution;
2. a timestamped **event log** (mouse, clicks, scroll, key activity, cursor-shape changes), on the **same clock** as the video frames.

Then a deterministic **renderer** composes the final video: a virtual camera (auto-zoom/pan), a smoothed, re-drawn cursor, a background, rounded corners, a shadow and motion blur. Every effect is a pure function of (raw video, events, settings), so it can be edited and re-rendered.

## 1. Tech stack & constraints

- Swift, SwiftUI + AppKit where needed. Swift 5 language mode. Minimum macOS 14.0. Apple Silicon first.
- ScreenCaptureKit, AVFoundation, CoreMedia, CoreVideo, Metal, CoreGraphics. No Electron, no web views, no ffmpeg in the app.
- XcodeGen (`project.yml`); builds via `xcodebuild`.
- Stable signing identity (Apple Development) so permissions persist.

Targets: `GlideCore` (framework), `Glide` (app), `glide-render` (CLI), `glide-fixture` (CLI), `GlideCoreTests`.

## 2. Project format

```
MyRecording.glide/
  manifest.json   screen.mov (raw, no cursor)   events.json   cursors/<hash>.png   settings.json (optional)
```
events.json: times in seconds relative to the first video frame PTS; positions in source-pixel coords, top-left origin.
Keys store only `kind`, never characters. `focusRects` from the Accessibility API (optional).

## 3. Capture

- SCK: display under the mouse, exclude Glide's windows, native pixel size, 60 fps max, no cursor, BGRA, sRGB, queueDepth 8. Only `.complete` frames; VFR; keep real PTS. HEVC ~0.15–0.25 bpp/frame.
- Event tap (listen-only) on its own thread; timestamp with `CMClockGetHostTimeClock`; convert `(loc − display.origin) × scale`.
- Cursor shapes: poll `NSCursor.currentSystem` ~30 Hz, save unique PNGs + hotspot.
- Permissions: Accessibility + Screen Recording, with onboarding and deep links.

## 4. Camera planner

- 240 Hz tracks. Cursor: critically damped spring (ω 28), blend to the exact click position within ~80 ms of each click.
- Activity (clicks, scrolls, keys, drags) → clusters (mergeGap 1.5 s, must fit at minZoom 1.4) → target rect padded 15% W, scale clamp(…, 1, maxZoom 2). leadIn 0.35 s, holdAfter 1.0 s, zoomOutGap 2.5 s, deadzone follow (safe area 70%), clamp to screen.
- Camera: critically damped springs on (cx, cy, log s), ω 9 pan / 7 zoom.
- Tests: single click, merge, split, bounds, determinism.

## 5. Renderer (Metal)

Canvas 1920×1080@60 default (4K, 1440p, vertical presets). Background gradient/image, content inset 7%, corner radius 14 px @1080p, SDF shadow. Mipmapped source, bicubic magnification. Cursor sprite scaled by cursorScale (1.5) × zoom. Motion blur: N sub-samples over a 180° shutter, skipped when static. Export H.264/HEVC with BT.709 tags, constant 60 fps, faster than real time at 1080p. One code path for preview and export.

## 6. App UI (M1)

Record/Stop, menu bar item, ⌘⇧2 to stop, hide windows while recording, save to ~/Movies/Glide, auto-render, AVPlayerView, settings sliders + Re-render, permissions onboarding.

## 7. Milestones

- **M1: prove the quality** (fixture, planner + tests, renderer + export, capture, minimal UI).
  Acceptance: crisp fixture frames, blur only in motion, AA corners, no out-of-bounds; a real 30 s recording whose zooms/cursor land on click targets on Retina; output duration = recording ±1 frame, no dropped/duplicated frames.
- **M2: editing**: timeline with editable zoom segments, trim, live MTKView preview with scrubbing, undo.
- **M3: audio & webcam**: system audio + mic, A/V sync clap test, webcam overlay track.
- **M4: polish**: click effects, keystroke overlay (opt-in), backgrounds, window/area recording, multi-display, ProRes/GIF, social presets, P3, long recordings, crash-safe writes.

## 8. Working rules

Step by step; build + test + summarize after each step; verify visually with extracted frames; GlideCore has no UI code; all tunables in `RenderSettings`; ask the user for things only they can do (permissions, signing, physical recording); no third-party deps without asking; commit after each working step.
