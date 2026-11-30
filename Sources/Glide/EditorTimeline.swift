import AppKit
import GlideCore
import SwiftUI

/// Ruler (scrub) · clip track (trim handles, click markers, speed) · zoom lane (zoom blocks) · one lane
/// per audio track · playhead.
/// Positions are proportional to recording time; the ruler is labelled in output time
/// (recording time / clip speed), so a sped-up clip reads shorter.
struct EditorTimeline: View {
    @EnvironmentObject var model: AppModel
    /// Pointer is over the clip track: its trim handles show.
    @State private var clipHover = false
    @ObservedObject var preview: PreviewController
    /// The side panel's tab (clicking an audio lane opens Audio).
    @AppStorage("inspectorTab") private var inspectorTab: InspectorTab = .background

    private let rulerH: CGFloat = 20
    private let clipH: CGFloat = 34
    private let laneH: CGFloat = 34
    private let audioH: CGFloat = 30
    private let gap: CGFloat = 6
    private let side: CGFloat = 10
    static let space = "timeline"

    /// Height of the audio lanes (one per track) plus their gaps (0 without audio).
    private var audioBlock: CGFloat { CGFloat(model.audioTracks.count) * (audioH + gap) }
    private var totalH: CGFloat { rulerH + clipH + laneH + 2 * gap + audioBlock }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - 2 * side, 1)
            let duration = max(model.duration, 0.01)
            let pps = width / duration
            let x: (Double) -> CGFloat = { side + CGFloat($0) * pps }
            let time: (CGFloat) -> Double = { min(max(Double(($0 - side) / pps), 0), duration) }

            ZStack(alignment: .topLeading) {
                ruler(duration: duration, speed: model.speed, pps: pps, x: x)
                    .frame(height: rulerH)
                    .contentShape(Rectangle())
                    .pointerCursor()
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in preview.seek(to: time(v.location.x)) })

                clipTrack(duration: duration, pps: pps, x: x, time: time)
                    .offset(y: rulerH + gap)

                ForEach(Array(model.audioTracks.enumerated()), id: \.element.kind) { i, track in
                    audioLane(track, duration: duration, x: x)
                        .offset(y: rulerH + gap + clipH + gap + laneH + gap + CGFloat(i) * (audioH + gap))
                }

                zoomLane(duration: duration, pps: pps, x: x, time: time)
                    .offset(y: rulerH + gap + clipH + gap)

                // Playhead: a line with a knob on the ruler.
                ZStack(alignment: .top) {
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: totalH)
                        .shadow(color: .black.opacity(0.4), radius: 1.5)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white)
                        .frame(width: 11, height: 14)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                }
                .offset(x: x(preview.currentTime) - 5.5)
                .allowsHitTesting(false)
            }
            .coordinateSpace(name: Self.space)
        }
        .frame(height: totalH)
        .disabled(!preview.isLoaded)
        .opacity(preview.isLoaded ? 1 : 0.5)
    }

    // MARK: Ruler

    private func ruler(duration: Double, speed: Double, pps: CGFloat, x: @escaping (Double) -> CGFloat) -> some View {
        // Ticks in output seconds; `x` takes recording seconds.
        let outPPS = pps * CGFloat(speed)
        let outDuration = duration / speed
        let step: Double = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300].first { CGFloat($0) * outPPS >= 60 } ?? 600
        return Canvas { ctx, size in
            var t = 0.0
            while t <= outDuration + 1e-9 {
                let px = x(t * speed)
                ctx.fill(Path(CGRect(x: px, y: size.height - 6, width: 1, height: 6)), with: .color(Theme.textMuted))
                ctx.draw(Text(timecodeShort(t)).font(.system(size: 9.5, weight: .regular).monospacedDigit()).foregroundColor(Theme.textMuted),
                         at: CGPoint(x: px + 2, y: 1), anchor: .topLeading)
                let minor = step / 5
                for k in 1..<5 where t + Double(k) * minor < outDuration {
                    ctx.fill(Path(CGRect(x: x((t + Double(k) * minor) * speed), y: size.height - 3, width: 1, height: 3)),
                             with: .color(Theme.textMuted.opacity(0.45)))
                }
                t += step
            }
        }
    }

    // MARK: Clip track + trim

    private func clipTrack(duration: Double, pps: CGFloat, x: @escaping (Double) -> CGFloat,
                           time: @escaping (CGFloat) -> Double) -> some View {
        let r = model.edits.range(duration: duration)
        let clicks = model.project?.events.clicks.filter { $0.phase == "down" }.map(\.t) ?? []
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.hover)
                .frame(width: x(duration) - x(0), height: clipH)
                .offset(x: x(0))
            // Kept range = the clip. Click to select (inspector shows its speed); right-click for speed.
            ClipBlock(selected: model.clipSelected, speed: model.speed,
                      width: max(x(r.end) - x(r.start), 2), height: clipH)
                .onTapGesture { model.selectClip() }
                .contextMenu { SpeedMenu() }
                .help("Click to select the clip and change its speed")
                .offset(x: x(r.start)) // last, after the gestures (see TrimHandle)
            // Click markers.
            Canvas { ctx, _ in
                for t in clicks {
                    ctx.fill(Path(ellipseIn: CGRect(x: x(t) - 2.5, y: clipH / 2 - 2.5, width: 5, height: 5)),
                             with: .color(.white.opacity(0.75)))
                }
            }
            .frame(height: clipH)
            .allowsHitTesting(false)
            TrimHandle(leading: true, value: r.start, px: x(r.start), height: clipH, pps: pps, preview: preview,
                       trackHover: clipHover)
            TrimHandle(leading: false, value: r.end, px: x(r.end), height: clipH, pps: pps, preview: preview,
                       trackHover: clipHover)
        }
        .frame(height: clipH, alignment: .topLeading)
        .onHover { h in withAnimation(Theme.hoverAnimation) { clipHover = h } }
    }

    // MARK: Audio lane

    /// One track's waveform (scaled by its level and volume), mirrored around the centre line,
    /// in the track's colour. Trimmed-away parts are dimmed. Click to open the Audio tab.
    private func audioLane(_ track: MediaTrack, duration: Double, x: @escaping (Double) -> CGFloat) -> some View {
        let r = model.edits.range(duration: duration)
        let kind = track.kind
        let wave = model.waveforms[kind]
        let vol = model.edits.volume(kind) * (track.gain ?? 1)
        let color = AudioStyle.color(kind)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.hover)
                .frame(width: x(duration) - x(0), height: audioH)
                .offset(x: x(0))
            Canvas { ctx, size in
                let mid = size.height / 2
                let colW: CGFloat = 2
                if let wave, vol > 0 {
                    var path = Path()
                    var px = x(0)
                    while px < x(duration) {
                        let t0 = Double((px - x(0)) / (x(duration) - x(0))) * duration
                        let t1 = Double((px + colW - x(0)) / (x(duration) - x(0))) * duration
                        // Perceptual-ish scale so quiet speech is still visible.
                        let p = CGFloat(min(sqrt(Double(wave.peak(from: t0, to: t1)) * vol), 1))
                        let h = max(p * (mid - 2), 0.5)
                        path.addRect(CGRect(x: px, y: mid - h, width: colW - 0.5, height: 2 * h))
                        px += colW
                    }
                    ctx.fill(path, with: .color(color.opacity(0.75)))
                }
                // Dim the trimmed-away parts.
                ctx.fill(Path(CGRect(x: x(0), y: 0, width: x(r.start) - x(0), height: size.height)),
                         with: .color(Theme.surface.opacity(0.65)))
                ctx.fill(Path(CGRect(x: x(r.end), y: 0, width: x(duration) - x(r.end), height: size.height)),
                         with: .color(Theme.surface.opacity(0.65)))
            }
            .frame(height: audioH)
            .allowsHitTesting(false)
            // Which track this is, at the left edge.
            Image(systemName: kind == "mic" ? (vol == 0 ? "mic.slash.fill" : "mic.fill")
                                            : (vol == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.55)))
                .offset(x: x(0) + 5, y: (audioH - 18) / 2)
                .allowsHitTesting(false)
            if wave == nil {
                ProgressView().controlSize(.mini).offset(x: x(0) + 32, y: audioH / 2 - 8)
            }
        }
        .frame(height: audioH, alignment: .topLeading)
        .contentShape(Rectangle())
        .pointerCursor()
        .onTapGesture {
            model.selectedZoomID = nil
            model.clipSelected = false
            inspectorTab = .audio
        }
        .help("\(kind == "mic" ? "Microphone" : "System audio"). Click to change its volume.")
    }

    // MARK: Zoom lane

    private func zoomLane(duration: Double, pps: CGFloat, x: @escaping (Double) -> CGFloat,
                          time: @escaping (CGFloat) -> Double) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.hover)
                .frame(width: x(duration) - x(0), height: laneH)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { loc in model.addZoom(at: time(loc.x + x(0))) }
                .onTapGesture { model.selectedZoomID = nil; model.clipSelected = false }
                .offset(x: x(0)) // last, after the gestures (see TrimHandle)
            if model.displayedZooms.isEmpty {
                if !model.settings.autoZoom && !model.zoomsAreEdited {
                    // Auto zoom is a global setting: say so, or every new recording looks broken.
                    HStack(spacing: 8) {
                        Text("Auto zoom is off.").font(.system(size: 11.5)).foregroundStyle(Theme.textMuted)
                        Button("Turn On") { model.settings.autoZoom = true }
                            .buttonStyle(GlideButtonStyle(kind: .primary, size: .small))
                        Text("Or double-click to add a zoom.").font(.system(size: 11.5)).foregroundStyle(Theme.textMuted)
                    }
                    .frame(height: laneH)
                    .offset(x: x(0) + 8)
                } else {
                    Text("No zooms. Double-click to add one.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.textMuted)
                        .offset(x: x(0) + 8, y: laneH / 2 - 7)
                        .allowsHitTesting(false)
                }
            }
            ForEach(model.displayedZooms) { seg in
                ZoomBlock(segment: seg, selected: seg.id == model.selectedZoomID, edited: model.zoomsAreEdited,
                          width: max(x(min(seg.end, duration)) - x(seg.start), 8), height: laneH, pps: pps, preview: preview)
                    .offset(x: x(seg.start))
            }
        }
        .frame(height: laneH, alignment: .topLeading)
    }
}

/// Trim handle. Uses the drag *translation* from the value at drag start (robust to layout changes
/// while dragging, and independent of coordinate spaces).
private struct TrimHandle: View {
    @EnvironmentObject var model: AppModel
    let leading: Bool
    let value: Double
    let px: CGFloat
    let height: CGFloat
    let pps: CGFloat
    let preview: PreviewController
    let trackHover: Bool
    @State private var origin: Double?
    @State private var hovering = false

    static let grab: CGFloat = 14

    var body: some View {
        let active = hovering || origin != nil
        // A pill just inside the clip's edge, shown while the clip is hovered or the handle is in use.
        ZStack {
            Color.clear
            Capsule()
                .fill(Color.white.opacity(active ? 1 : 0.8))
                .frame(width: 4, height: max(height * 0.5, 10))
                .shadow(color: .black.opacity(0.35), radius: 2)
                .opacity(trackHover || active ? 1 : 0)
        }
        .frame(width: Self.grab, height: height)
        .contentShape(Rectangle())
            .hoverState($hovering)
            .resizeCursor()
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { v in
                    if origin == nil {
                        origin = value
                        model.beginInteractive()
                    }
                    guard let origin else { return }
                    let t = origin + Double(v.translation.width / pps)
                    if leading { model.dragTrim(start: t) } else { model.dragTrim(end: t) }
                    let r = model.edits.range(duration: model.duration)
                    preview.seek(to: leading ? r.start : r.end)
                }
                .onEnded { _ in
                    origin = nil
                    model.endInteractive()
                })
            .help(leading ? "Drag to trim the start" : "Drag to trim the end")
            // Must stay last: .offset moves drawing but not layout, and gestures attached after an
            // offset hit-test at the un-offset position.
            .offset(x: leading ? px : px - Self.grab)
    }
}

private struct ZoomBlock: View {
    @EnvironmentObject var model: AppModel
    let segment: ZoomSegment
    let selected: Bool
    let edited: Bool
    let width: CGFloat
    let height: CGFloat
    let pps: CGFloat
    let preview: PreviewController
    @State private var origin: ZoomSegment?
    @State private var hovering = false

    var body: some View {
        let fill = Theme.zoom
        RoundedRectangle(cornerRadius: 8)
            .fill(LinearGradient(colors: [fill.opacity(selected ? 1 : hovering ? 0.85 : 0.7), fill.opacity(selected ? 0.85 : hovering ? 0.7 : 0.55)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.white : fill.opacity(hovering ? 1 : 0.8),
                                                                     lineWidth: selected ? 2 : 1))
            .shadow(color: fill.opacity(selected || hovering ? 0.45 : 0), radius: 6, y: 1)
            .overlay(alignment: .leading) {
                HStack(spacing: 3) {
                    Image(systemName: segment.follow ? "cursorarrow.motionlines" : "scope")
                    Text(String(format: "%.1f×", segment.scale))
                }
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(.white)
                .padding(.leading, 9)
                .lineLimit(1)
                .opacity(width > 44 ? 1 : 0)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .hoverState($hovering)
            .pointerCursor()
            .onTapGesture { model.selectedZoomID = segment.id; preview.seek(to: segment.start + min(0.6, (segment.end - segment.start) / 2)) }
            .gesture(drag(dStart: true, dEnd: true))
            .overlay(alignment: .leading) { edgeHandle.gesture(drag(dStart: true, dEnd: false)) }
            .overlay(alignment: .trailing) { edgeHandle.gesture(drag(dStart: false, dEnd: true)) }
            .animation(Theme.hoverAnimation, value: hovering)
            .contextMenu {
                Button("Delete Zoom") { model.deleteZoom(id: segment.id) }
                Button(segment.follow ? "Use Fixed Position" : "Follow Cursor") {
                    model.updateZoom(id: segment.id, interactive: false) { $0.follow.toggle() }
                }
            }
            .help(edited ? "Click to select, ⌫ to delete. Drag to move, drag edges to resize."
                         : "Automatic zoom. Click to select, ⌫ to delete. Editing turns zooms into an editable list.")
    }

    /// Resize grab area at an edge, with a pill just inside it while the block is hovered or dragged.
    private var edgeHandle: some View {
        ZStack {
            Color.white.opacity(0.001)
            Capsule()
                .fill(Color.white.opacity(0.9))
                .frame(width: 3, height: max(height * 0.5, 8))
                .shadow(color: .black.opacity(0.3), radius: 1.5)
                .opacity((hovering || origin != nil) && width > 30 ? 1 : 0)
        }
        .frame(width: 10, height: height)
        .contentShape(Rectangle())
        .resizeCursor()
    }

    private func drag(dStart: Bool, dEnd: Bool) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { v in
                if origin == nil {
                    origin = segment
                    model.selectedZoomID = segment.id
                    model.beginInteractive()
                }
                guard let origin else { return }
                let dt = Double(v.translation.width / pps)
                model.dragZoom(id: origin.id, origin: origin, dStart: dStart ? dt : 0, dEnd: dEnd ? dt : 0)
            }
            .onEnded { _ in
                origin = nil
                model.endInteractive()
            }
    }
}

/// Speed picker used in the clip's context menu and the inspector.
struct SpeedMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker("Speed", selection: Binding(get: { model.speed }, set: { model.setSpeed($0) })) {
            ForEach(ProjectEdits.speedPresets, id: \.self) { v in
                Text(speedLabel(v)).tag(v)
            }
        }
        .pickerStyle(.inline)
    }
}

func speedLabel(_ v: Double) -> String {
    v == v.rounded() ? String(format: "%.0f×", v) : String(format: "%g×", (v * 100).rounded() / 100)
}

func timecodeShort(_ t: Double) -> String {
    let s = Int(t.rounded(.down))
    if t != floor(t) { return String(format: "%d:%02d.%d", s / 60, s % 60, Int((t - floor(t)) * 10)) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// The clip on the clip track: gradient, hover lift, selection ring, speed badge.
private struct ClipBlock: View {
    let selected: Bool
    let speed: Double
    let width: CGFloat
    let height: CGFloat
    @State private var hovering = false

    var body: some View {
        let c = Theme.clip
        RoundedRectangle(cornerRadius: 8)
            .fill(LinearGradient(colors: [c.opacity(selected ? 0.75 : hovering ? 0.6 : 0.5), c.opacity(selected ? 0.6 : hovering ? 0.45 : 0.36)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.white : c.opacity(hovering ? 1 : 0.75), lineWidth: selected ? 2 : 1))
            .shadow(color: c.opacity(selected || hovering ? 0.35 : 0), radius: 6, y: 1)
            .overlay(alignment: .leading) {
                Label("Clip", systemImage: "film")
                    .labelStyle(TightLabelStyle())
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.leading, 12)
                    .opacity(width > 120 ? 1 : 0)
            }
            .overlay(alignment: .trailing) {
                if speed != 1 {
                    Label(speedLabel(speed), systemImage: "hare.fill")
                        .labelStyle(TightLabelStyle())
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.35)))
                        .padding(.trailing, 16)
                        .opacity(width > 90 ? 1 : 0)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .hoverState($hovering)
            .pointerCursor()
    }
}
