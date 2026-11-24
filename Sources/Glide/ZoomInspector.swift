import GlideCore
import SwiftUI

/// Settings-panel section for the zooms: the selected zoom's level/position, or list-level actions.
struct ZoomInspector: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let seg = model.selectedZoom {
            Section("Selected zoom") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Zoom level")
                        Spacer()
                        Text(String(format: "%.2f×", seg.scale)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(get: { seg.scale }, set: { v in
                        model.beginInteractive()
                        model.updateZoom(id: seg.id, interactive: true) { $0.scale = v }
                    }), in: 1.0...4.0, onEditingChanged: { editing in
                        if !editing { model.endInteractive() }
                    })
                }
                Toggle("Follow cursor", isOn: Binding(get: { seg.follow }, set: { v in
                    model.updateZoom(id: seg.id, interactive: false) { $0.follow = v }
                }))
                if let project = model.project {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(seg.follow ? "Starting position" : "Position").font(.callout)
                        ZoomPositionPicker(segment: seg, project: project)
                    }
                }
                HStack {
                    Text(String(format: "%@ – %@", timecode(seg.start / model.speed), timecode(seg.end / model.speed)))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) { model.deleteZoom(id: seg.id) } label: { Label("Delete", systemImage: "trash") }
                        .help("Delete this zoom (⌫)")
                }
            }
        } else {
            Section("Zooms") {
                HStack {
                    Text(model.zoomsAreEdited ? "Edited (\(model.displayedZooms.count))"
                         : model.settings.autoZoom ? "Automatic (\(model.displayedZooms.count))" : "Auto zoom is off")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add at Playhead") { model.addZoom(at: model.preview.currentTime) }
                        .disabled(model.project == nil)
                }
                if model.zoomsAreEdited {
                    Button("Reset to Automatic Zooms") { model.resetZoomsToAutomatic() }
                }
                Text("Select a zoom on the timeline to edit it. Double-click the zoom lane to add one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A miniature of the screen: click/drag to place the zoom. Shows the viewport and recorded clicks.
struct ZoomPositionPicker: View {
    @EnvironmentObject var model: AppModel
    let segment: ZoomSegment
    let project: GlideProject

    var body: some View {
        let W = Double(project.manifest.videoWidth), H = Double(project.manifest.videoHeight)
        GeometryReader { geo in
            let k = Double(geo.size.width) / W
            let vw = W / segment.scale * k, vh = H / segment.scale * k
            let c = CameraPlanner.clampCenter(x: segment.centerX, y: segment.centerY, scale: segment.scale, W: W, H: H)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.18))
                Canvas { ctx, _ in
                    for click in project.events.clicks where click.phase == "down" {
                        let inside = click.t >= segment.start && click.t <= segment.end
                        ctx.fill(Path(ellipseIn: CGRect(x: click.x * k - 2, y: click.y * k - 2, width: 4, height: 4)),
                                 with: .color(inside ? .orange : .secondary.opacity(0.6)))
                    }
                }
                Rectangle()
                    .stroke(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.12))
                    .frame(width: vw, height: vh)
                    .offset(x: c.x * k - vw / 2, y: c.y * k - vh / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    model.beginInteractive()
                    let p = CameraPlanner.clampCenter(x: Double(v.location.x) / k, y: Double(v.location.y) / k,
                                                      scale: segment.scale, W: W, H: H)
                    model.updateZoom(id: segment.id, interactive: true) { $0.centerX = p.x; $0.centerY = p.y }
                }
                .onEnded { _ in model.endInteractive() })
        }
        .aspectRatio(W / H, contentMode: .fit)
    }
}

/// Settings-panel section for the selected clip: its speed and length.
struct ClipInspector: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.clipSelected, model.project != nil {
            Section("Clip") {
                Picker("Speed", selection: Binding(get: { model.speed }, set: { model.setSpeed($0) })) {
                    ForEach(ProjectEdits.speedPresets, id: \.self) { v in
                        Text(speedLabel(v)).tag(v)
                    }
                }
                .pickerStyle(.menu)
                let r = model.edits.range(duration: model.duration)
                LabeledContent("Length") {
                    Text(model.speed == 1 ? timecode(r.end - r.start)
                         : "\(timecode(r.end - r.start)) → \(timecode((r.end - r.start) / model.speed))")
                        .monospacedDigit()
                }
                HStack {
                    if model.speed != 1 { Button("Normal Speed") { model.setSpeed(1) } }
                    if model.edits.trimStart > 0 || model.edits.trimEnd != nil { Button("Reset Trim") { model.resetTrim() } }
                }
                Text("Zooms stay on the moments they frame; automatic zooms are re-timed so they feel the same at any speed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings-panel section for the recorded audio tracks: volume and mute per track.
struct AudioInspector: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.audioTracks.isEmpty {
            Section("Audio") {
                ForEach(model.audioTracks, id: \.kind) { t in
                    let v = model.edits.volume(t.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Image(systemName: t.kind == "mic" ? "mic.fill" : "speaker.wave.2.fill")
                                .foregroundStyle(AudioStyle.color(t.kind))
                                .frame(width: 18)
                            Text(t.kind == "mic" ? (t.deviceName ?? "Microphone") : "System audio").lineLimit(1)
                            Spacer()
                            Text(v == 0 ? "Muted" : "\(Int((v * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                            Button {
                                model.setVolume(v == 0 ? 1 : 0, for: t.kind, interactive: false)
                            } label: {
                                Image(systemName: v == 0 ? "speaker.slash.fill" : "speaker.fill")
                            }
                            .buttonStyle(.borderless)
                            .help(v == 0 ? "Unmute" : "Mute")
                        }
                        Slider(value: Binding(get: { v }, set: { nv in
                            model.beginInteractive()
                            model.setVolume(nv, for: t.kind, interactive: true)
                        }), in: 0...1, onEditingChanged: { editing in
                            if !editing { model.endInteractive() }
                        })
                    }
                }
                if model.speed != 1 {
                    Text("Sped-up audio keeps its pitch.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

enum AudioStyle {
    static func color(_ kind: String) -> Color { kind == "mic" ? .orange : .teal }
}
