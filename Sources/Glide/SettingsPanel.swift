import GlideCore
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case background, cursor, zoom, camera, audio
    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "Background"
        case .cursor: return "Cursor"
        case .zoom: return "Zoom"
        case .camera: return "Camera"
        case .audio: return "Audio"
        }
    }

    var icon: String {
        switch self {
        case .background: return "photo.on.rectangle"
        case .cursor: return "cursorarrow"
        case .zoom: return "plus.magnifyingglass"
        case .camera: return "video"
        case .audio: return "speaker.wave.2"
        }
    }
}

/// The right-hand panel: Background / Cursor / Zoom / Camera / Audio tabs. Selecting the clip or a zoom on the
/// timeline replaces the tabs with that item's settings; the back arrow deselects it and returns to
/// the last tab.
struct SettingsPanel: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("inspectorTab") private var tab: InspectorTab = .background

    var body: some View {
        VStack(spacing: 0) {
            if let seg = model.selectedZoom {
                DetailHeader(title: "Zoom", icon: "plus.magnifyingglass") { model.selectedZoomID = nil }
                Divider()
                Form { SelectedZoomInspector(seg: seg) }
                    .formStyle(.grouped)
            } else if model.clipSelected, model.project != nil {
                DetailHeader(title: "Clip", icon: "film") { model.clipSelected = false }
                Divider()
                Form {
                    ClipInspector()
                }
                .formStyle(.grouped)
            } else {
                TabBar(selection: $tab)
                Divider()
                Form {
                    switch tab {
                    case .background: BackgroundTab()
                    case .cursor: CursorTab()
                    case .zoom: ZoomTab()
                    case .camera: CameraTab()
                    case .audio: AudioTab()
                    }
                }
                .formStyle(.grouped)
                if tab != .audio {
                    Divider()
                    HStack {
                        Spacer()
                        Button("Reset \(tab.title) Settings") { reset(tab) }
                            .help("Restore the default \(tab.title.lowercased()) settings")
                    }
                    .padding(10)
                }
            }
        }
    }

    private func reset(_ tab: InspectorTab) {
        let d = RenderSettings()
        var s = model.settings
        switch tab {
        case .background:
            s.background = d.background; s.backgroundImagePath = d.backgroundImagePath
            s.inset = d.inset; s.cornerRadius = d.cornerRadius; s.shadowOpacity = d.shadowOpacity; s.shadowRadius = d.shadowRadius
        case .camera:
            s.showWebcam = d.showWebcam; s.webcamPosition = d.webcamPosition; s.webcamShape = d.webcamShape
            s.webcamSize = d.webcamSize; s.webcamMargin = d.webcamMargin; s.webcamMirror = d.webcamMirror
            s.webcamShrinkOnZoom = d.webcamShrinkOnZoom
        case .cursor:
            s.showCursor = d.showCursor; s.cursorSmoothing = d.cursorSmoothing; s.cursorOmega = d.cursorOmega
            s.cursorScale = d.cursorScale; s.clickRipple = d.clickRipple
        case .zoom:
            s.autoZoom = d.autoZoom; s.maxZoom = d.maxZoom; s.zoomOmega = d.zoomOmega; s.panOmega = d.panOmega
            s.motionBlur = d.motionBlur; s.blurSamples = d.blurSamples; s.shutterAngle = d.shutterAngle
        case .audio:
            break
        }
        model.settings = s
    }
}

private struct TabBar: View {
    @Binding var selection: InspectorTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { t in
                Button { selection = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 15))
                        Text(t.title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(selection == t ? Color.accentColor : .secondary)
                    .background(RoundedRectangle(cornerRadius: 7)
                        .fill(selection == t ? Color.accentColor.opacity(0.15) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.title)
            }
        }
        .padding(8)
    }
}

/// Header of a clip/zoom detail view: back arrow to the tabs, and the item's name.
private struct DetailHeader: View {
    let title: String
    let icon: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])
            .help("Back (Esc)")
            Label(title, systemImage: icon).font(.headline)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
    }
}

// MARK: - Tabs

private struct BackgroundTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Section("Background") {
            Picker("Background", selection: $model.settings.background) {
                ForEach(BackgroundPreset.all, id: \.name) { p in
                    Text(p.name.capitalized).tag(p.name)
                }
            }
            SettingSlider(title: "Inset", value: $model.settings.inset, range: 0...0.2, format: "%.0f%%", scale: 100)
            SettingSlider(title: "Corner radius", value: $model.settings.cornerRadius, range: 0...40, format: "%.0f px")
            SettingSlider(title: "Shadow", value: $model.settings.shadowOpacity, range: 0...1, format: "%.2f")
        }
    }
}

private struct CameraTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.project?.manifest.webcam == nil {
            Section {
                Text("This recording has no camera. Turn on the camera in the recording bar before recording.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Webcam") {
                Toggle("Show webcam", isOn: $model.settings.showWebcam)
                Group {
                    Picker("Position", selection: $model.settings.webcamPosition) {
                        Text("Bottom right").tag("bottomRight")
                        Text("Bottom left").tag("bottomLeft")
                        Text("Top right").tag("topRight")
                        Text("Top left").tag("topLeft")
                    }
                    Picker("Shape", selection: $model.settings.webcamShape) {
                        Text("Circle").tag("circle")
                        Text("Rounded square").tag("square")
                        Text("Landscape").tag("landscape")
                    }
                    SettingSlider(title: "Size", value: $model.settings.webcamSize, range: 0.1...0.45, format: "%.0f%%", scale: 100)
                    Toggle("Shrink while zoomed in", isOn: $model.settings.webcamShrinkOnZoom)
                    Toggle("Mirror", isOn: $model.settings.webcamMirror)
                }
                .disabled(!model.settings.showWebcam)
            }
        }
    }
}

private struct AudioTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.audioTracks.isEmpty {
            Section {
                Text("This recording has no audio. Turn on system audio or the microphone in the recording bar before recording.")
                    .foregroundStyle(.secondary)
            }
        } else {
            AudioInspector()
        }
    }
}

private struct CursorTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Section("Cursor") {
            Toggle("Show cursor", isOn: $model.settings.showCursor)
            SettingSlider(title: "Cursor size", value: $model.settings.cursorScale, range: 0.5...3.0, format: "%.2f×")
                .disabled(!model.settings.showCursor)
        }
        Section("Movement") {
            Toggle("Smooth cursor", isOn: $model.settings.cursorSmoothing)
            SettingSlider(title: "Smoothing ω", value: $model.settings.cursorOmega, range: 5...60, format: "%.0f")
                .disabled(!model.settings.cursorSmoothing)
        }
        Section("Clicks") {
            Toggle("Click ripple", isOn: $model.settings.clickRipple)
        }
    }
}

private struct ZoomTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZoomListSection()
        Section("Auto zoom") {
            Toggle("Auto zoom", isOn: $model.settings.autoZoom)
                .help("Zoom in automatically on clicks and typing, for every recording")
            SettingSlider(title: "Max zoom", value: $model.settings.maxZoom, range: 1.0...3.5, format: "%.2f×")
            SettingSlider(title: "Zoom spring ω", value: $model.settings.zoomOmega, range: 2...20, format: "%.1f")
            SettingSlider(title: "Pan spring ω", value: $model.settings.panOmega, range: 2...20, format: "%.1f")
        }
        Section("Motion blur") {
            Toggle("Motion blur", isOn: $model.settings.motionBlur)
            SettingSlider(title: "Max samples", value: Binding(get: { Double(model.settings.blurSamples) },
                                                               set: { model.settings.blurSamples = Int($0.rounded()) }),
                          range: 2...64, format: "%.0f")
                .disabled(!model.settings.motionBlur)
            SettingSlider(title: "Shutter angle", value: $model.settings.shutterAngle, range: 30...360, format: "%.0f°")
                .disabled(!model.settings.motionBlur)
        }
    }
}

struct SettingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String
    var scale: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value * scale)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}
