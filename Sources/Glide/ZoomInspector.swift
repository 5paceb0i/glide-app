import GlideCore
import SwiftUI

/// Detail view for the selected zoom: level, follow, position, time range, delete.
struct SelectedZoomInspector: View {
    @EnvironmentObject var model: AppModel
    let seg: ZoomSegment

    var body: some View {
        Card("Zoom") {
            SettingSlider(title: "Zoom level", value: Binding(get: { seg.scale }, set: { v in
                model.beginInteractive()
                model.updateZoom(id: seg.id, interactive: true) { $0.scale = v }
            }), range: 1.0...4.0, format: "%.2f×", onEditingChanged: { editing in
                if !editing { model.endInteractive() }
            })
            Toggle("Follow cursor", isOn: Binding(get: { seg.follow }, set: { v in
                model.updateZoom(id: seg.id, interactive: false) { $0.follow = v }
            }))
            Toggle("Zoom whole canvas", isOn: Binding(get: { seg.zoomsCanvas(model.settings) }, set: { v in
                model.setZoomCanvas(id: seg.id, v)
            }))
            .help("Magnify the background and frame too, so zooming near an edge shrinks the padding there")
            if model.displayedZooms.count > 1 {
                let done = model.allZoomsMatch(seg.id)
                Button {
                    withAnimation(Theme.hoverAnimation) { model.applyZoomSettingsToAll(from: seg.id) }
                } label: {
                    Label(done ? "All Zooms Match" : "Apply to All Zooms",
                          systemImage: done ? "checkmark" : "square.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
                .disabled(done)
                .help("Use this zoom's level, follow and canvas settings for every zoom. Positions stay as they are.")
            }
        }
        if let project = model.project {
            Card(seg.follow ? "Starting position" : "Position") {
                ZoomPositionPicker(segment: seg, project: project)
                Hint("Click or drag to choose where the zoom points. Dots are your clicks.")
            }
        }
        Card("Timing") {
            SettingRow("Time") {
                Text(String(format: "%@ – %@", timecode(seg.start / model.speed), timecode(seg.end / model.speed)))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
            }
            Button(role: .destructive) { model.deleteZoom(id: seg.id) } label: {
                Label("Delete Zoom", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .buttonStyle(GlideButtonStyle(kind: .secondary))
            .foregroundStyle(Theme.record)
            .help("Delete this zoom (⌫)")
        }
    }
}

/// Zoom tab section: the zoom list's state and actions.
struct ZoomListSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Zooms") {
            SettingRow(model.zoomsAreEdited ? "Edited" : model.settings.autoZoom ? "Automatic" : "Auto zoom is off") {
                ValuePill(text: "\(model.displayedZooms.count)")
            }
            HStack(spacing: 8) {
                Button { model.addZoom(at: model.preview.currentTime) } label: {
                    Label("Add at Playhead", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
                .disabled(model.project == nil)
                if model.zoomsAreEdited {
                    Button { model.resetZoomsToAutomatic() } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
                    .help("Reset to automatic zooms")
                }
            }
            Hint("Click a zoom on the timeline to edit it. Double-click the zoom lane to add one.")
        }
    }
}

/// A miniature of the screen: click/drag to place the zoom. Shows the viewport and recorded clicks.
struct ZoomPositionPicker: View {
    @EnvironmentObject var model: AppModel
    let segment: ZoomSegment
    let project: GlideProject
    @State private var hovering = false

    var body: some View {
        // Shows the area the camera moves in (the crop, or the whole canvas with "Zoom whole
        // canvas", the recording outlined in it); zoom centres are stored in video pixels.
        let crop = project.cropRect
        let area = project.cameraRect(settings: model.settings, canvas: segment.zoomsCanvas(model.settings))
        let W = area.width, H = area.height, ox = area.minX, oy = area.minY
        GeometryReader { geo in
            let k = Double(geo.size.width) / W
            let vw = W / segment.scale * k, vh = H / segment.scale * k
            let c = CameraPlanner.clampCenter(x: segment.centerX - ox, y: segment.centerY - oy, scale: segment.scale, W: W, H: H)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.canvas)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(hovering ? Theme.accent.opacity(0.5) : Theme.border))
                if area != crop {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Theme.border)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.hover))
                        .frame(width: crop.width * k, height: crop.height * k)
                        .offset(x: (crop.minX - ox) * k, y: (crop.minY - oy) * k)
                }
                Canvas { ctx, _ in
                    for click in project.events.clicks where click.phase == "down" {
                        let inside = click.t >= segment.start && click.t <= segment.end
                        ctx.fill(Path(ellipseIn: CGRect(x: (click.x - ox) * k - 2, y: (click.y - oy) * k - 2, width: 4, height: 4)),
                                 with: .color(inside ? .orange : .secondary.opacity(0.6)))
                    }
                }
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Theme.accent, lineWidth: 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Theme.accent.opacity(0.16)))
                    .frame(width: vw, height: vh)
                    .offset(x: c.x * k - vw / 2, y: c.y * k - vh / 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    model.beginInteractive()
                    let p = CameraPlanner.clampCenter(x: Double(v.location.x) / k, y: Double(v.location.y) / k,
                                                      scale: segment.scale, W: W, H: H)
                    model.updateZoom(id: segment.id, interactive: true) { $0.centerX = p.x + ox; $0.centerY = p.y + oy }
                }
                .onEnded { _ in model.endInteractive() })
        }
        .aspectRatio(W / H, contentMode: .fit)
        .hoverState($hovering)
        .pointerCursor()
    }
}

/// Detail view for the selected clip: its speed and length.
struct ClipInspector: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.project != nil {
            let r = model.edits.range(duration: model.duration)
            Card("Playback speed") {
                SpeedChips()
                Hint("Zooms stay on the moments they frame; automatic zooms are re-timed so they feel the same at any speed.")
            }
            Card("Length") {
                SettingRow("Duration") {
                    Text(model.speed == 1 ? timecode(r.end - r.start)
                         : "\(timecode(r.end - r.start)) → \(timecode((r.end - r.start) / model.speed))")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
                if model.speed != 1 || model.edits.trimStart > 0 || model.edits.trimEnd != nil {
                    HStack(spacing: 8) {
                        if model.speed != 1 {
                            Button { model.setSpeed(1) } label: { Text("Normal Speed").frame(maxWidth: .infinity) }
                                .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
                        }
                        if model.edits.trimStart > 0 || model.edits.trimEnd != nil {
                            Button { model.resetTrim() } label: { Text("Reset Trim").frame(maxWidth: .infinity) }
                                .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
                        }
                    }
                }
            }
        }
    }
}

/// Speed presets as a grid of chips.
private struct SpeedChips: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(ProjectEdits.speedPresets, id: \.self) { v in
                Chip(title: speedLabel(v), selected: abs(model.speed - v) < 1e-6) {
                    withAnimation(Theme.hoverAnimation) { model.setSpeed(v) }
                }
            }
        }
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .regular).monospacedDigit())
                .foregroundStyle(selected ? Color.primary : Theme.textMuted)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(selected ? Theme.accentSoft : hovering ? Theme.hover : Theme.canvas.opacity(0.5)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Theme.accent : Theme.border,
                                                                         lineWidth: selected ? 1.5 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
    }
}

/// Audio tab: volume and mute per recorded track.
struct AudioInspector: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.audioTracks.isEmpty {
            ForEach(model.audioTracks, id: \.kind) { t in
                let v = model.edits.volume(t.kind)
                Card(t.kind == "mic" ? "Microphone" : "System audio") {
                    HStack(spacing: 10) {
                        Image(systemName: t.kind == "mic" ? "mic.fill" : "speaker.wave.2.fill")
                            .foregroundStyle(AudioStyle.color(t.kind))
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(AudioStyle.color(t.kind).opacity(0.15)))
                        Text(t.kind == "mic" ? (t.deviceName ?? "Microphone") : "System audio")
                            .font(.system(size: 12.5)).lineLimit(1)
                        Spacer()
                        Button {
                            withAnimation(Theme.hoverAnimation) { model.setVolume(v == 0 ? 1 : 0, for: t.kind, interactive: false) }
                        } label: {
                            Image(systemName: v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .buttonStyle(IconButtonStyle(active: v == 0))
                        .help(v == 0 ? "Unmute" : "Mute")
                    }
                    SettingSlider(title: "Volume", value: Binding(get: { v }, set: { nv in
                        model.beginInteractive()
                        // Snaps to 100 % on the way past it.
                        model.setVolume(abs(nv - 1) < 0.04 ? 1 : nv, for: t.kind, interactive: true)
                    }), range: 0...ProjectEdits.maxVolume, format: "%.0f%%", scale: 100, onEditingChanged: { editing in
                        if !editing { model.endInteractive() }
                    })
                    if v > 1 {
                        Hint("Boosted. Loud peaks are softened so they don't distort.")
                    }
                }
            }
            Hint("Glide levels each recording to a clear speaking volume (about −16 LUFS, the usual level for online video). 100 % is that level.")
            if model.speed != 1 {
                Hint("Sped-up audio keeps its pitch.")
            }
        }
    }
}

enum AudioStyle {
    static func color(_ kind: String) -> Color { kind == "mic" ? .orange : .teal }
}
