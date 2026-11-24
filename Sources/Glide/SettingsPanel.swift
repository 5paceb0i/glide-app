import GlideCore
import SwiftUI

struct SettingsPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                ClipInspector()
                ZoomInspector()
                AudioInspector()
                Section("Auto zoom") {
                    Toggle("Auto zoom", isOn: $model.settings.autoZoom)
                        .help("Zoom in automatically on clicks and typing, for every recording")
                    slider("Max zoom", $model.settings.maxZoom, 1.0...3.5, "%.2f×")
                    slider("Zoom spring ω", $model.settings.zoomOmega, 2...20, "%.1f")
                    slider("Pan spring ω", $model.settings.panOmega, 2...20, "%.1f")
                }
                Section("Cursor") {
                    Toggle("Smooth cursor", isOn: $model.settings.cursorSmoothing)
                    slider("Smoothing ω", $model.settings.cursorOmega, 5...60, "%.0f")
                        .disabled(!model.settings.cursorSmoothing)
                    slider("Cursor size", $model.settings.cursorScale, 0.5...3.0, "%.2f×")
                    Toggle("Click ripple", isOn: $model.settings.clickRipple)
                }
                Section("Motion blur") {
                    Toggle("Motion blur", isOn: $model.settings.motionBlur)
                    intSlider("Max samples", $model.settings.blurSamples, 2...64)
                        .disabled(!model.settings.motionBlur)
                    slider("Shutter angle", $model.settings.shutterAngle, 30...360, "%.0f°")
                        .disabled(!model.settings.motionBlur)
                }
                if model.project?.manifest.webcam != nil {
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
                            slider("Size", $model.settings.webcamSize, 0.1...0.45, "%.0f%%", scale: 100)
                            Toggle("Shrink while zoomed in", isOn: $model.settings.webcamShrinkOnZoom)
                            Toggle("Mirror", isOn: $model.settings.webcamMirror)
                        }
                        .disabled(!model.settings.showWebcam)
                    }
                }
                Section("Look") {
                    Picker("Background", selection: $model.settings.background) {
                        ForEach(BackgroundPreset.all, id: \.name) { p in
                            Text(p.name.capitalized).tag(p.name)
                        }
                    }
                    slider("Inset", $model.settings.inset, 0...0.2, "%.0f%%", scale: 100)
                    slider("Corner radius", $model.settings.cornerRadius, 0...40, "%.0f px")
                    slider("Shadow", $model.settings.shadowOpacity, 0...1, "%.2f")
                }
                Section("Output") {
                    Picker("Size", selection: outputPreset) {
                        Text("1080p").tag("1080p")
                        Text("1440p").tag("1440p")
                        Text("4K").tag("4k")
                        Text("Vertical 1080×1920").tag("vertical")
                    }
                    Picker("Codec", selection: $model.settings.codec) {
                        Text("H.264").tag("h264")
                        Text("HEVC").tag("hevc")
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Defaults") { model.settings = RenderSettings() }
                Spacer()
                ExportButtons()
            }
            .padding(12)
        }
    }

    private var outputPreset: Binding<String> {
        Binding {
            switch (model.settings.outputWidth, model.settings.outputHeight) {
            case (2560, 1440): return "1440p"
            case (3840, 2160): return "4k"
            case (1080, 1920): return "vertical"
            default: return "1080p"
            }
        } set: { v in
            let size: (Int, Int) = ["1440p": (2560, 1440), "4k": (3840, 2160), "vertical": (1080, 1920)][v] ?? (1920, 1080)
            model.settings.outputWidth = size.0
            model.settings.outputHeight = size.1
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ format: String, scale: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue * scale)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func intSlider(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        slider(title, Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
               Double(range.lowerBound)...Double(range.upperBound), "%.0f")
    }
}
