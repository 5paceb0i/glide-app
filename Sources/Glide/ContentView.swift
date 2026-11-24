import AVKit
import GlideCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.permissionsGranted {
                HSplitView {
                    MainPane()
                        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    SettingsPanel()
                        .frame(minWidth: 300, idealWidth: 320, maxWidth: 380)
                }
            } else {
                PermissionsView()
            }
        }
        .background(WindowAccessor { model.attachMainWindow($0) })
        .sheet(isPresented: $model.showExportSheet) { ExportSheet().environmentObject(model) }
        .onAppear {
            model.refreshPermissions()
            model.openMainWindowAction = { openWindow(id: "main") }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
    }
}

private struct MainPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(12)
            Divider()
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if model.project != nil {
                    PreviewArea(preview: model.preview,
                                aspect: Double(model.settings.outputWidth) / Double(model.settings.outputHeight))
                } else {
                    placeholder
                }
                if case .rendering(let p) = model.phase {
                    VStack(spacing: 10) {
                        ProgressView(value: p).frame(width: 260)
                        Text("Rendering… \(Int(p * 100))%").font(.callout).foregroundStyle(.secondary)
                        Button("Cancel") { model.cancelExport() }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if model.project != nil {
                Divider()
                TransportBar(preview: model.preview)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                EditorTimeline(preview: model.preview)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            Divider()
            statusBar
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                if model.isRecording { Task { await model.stopRecording() } } else { model.showRecordingBar() }
            } label: {
                Label(model.isRecording ? "Stop" : "New Recording",
                      systemImage: model.isRecording ? "stop.circle.fill" : "record.circle")
                    .frame(minWidth: 80)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(model.isRecording ? .gray : .red)
            .disabled(model.phase == .starting || model.phase == .saving)
            .help("Choose what to record (⌘N)")

            Button("Open Project…") { model.openProject() }
                .disabled(model.isBusy)

            Spacer()

            if model.project != nil {
                Button { model.revealOutput() } label: { Label("Show in Finder", systemImage: "folder") }
                ExportButtons()
            }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.dashed.badge.record")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Click New Recording to choose a display or window to record.")
                .foregroundStyle(.secondary)
            Text("Stop with ⌘⇧2 or from the menu bar. Recordings are saved to ~/Movies/Glide.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private var statusBar: some View {
        HStack {
            switch model.phase {
            case .idle: Text("Ready")
            case .starting: Text("Starting…")
            case .recording: Text("Recording…")
            case .saving: Text("Saving…")
            case .rendering: Text("Rendering…")
            case .ready: Text(model.lastRenderSummary ?? "Done")
            case .failed(let msg): Text(msg).foregroundStyle(.red)
            }
            Spacer()
            if let p = model.project {
                Text(p.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(.callout)
    }
}

private struct PreviewArea: View {
    @ObservedObject var preview: PreviewController
    let aspect: Double

    var body: some View {
        ZStack {
            PreviewView(controller: preview)
                .aspectRatio(aspect, contentMode: .fit)
                .opacity(preview.isLoaded ? 1 : 0)
            if let err = preview.loadError {
                Text(err).foregroundStyle(.red).padding()
            } else if !preview.isLoaded {
                ProgressView()
            }
        }
        .padding(16)
    }
}

struct TransportBar: View {
    @ObservedObject var preview: PreviewController

    var body: some View {
        HStack(spacing: 12) {
            Button { preview.togglePlay() } label: {
                Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!preview.isLoaded)

            Text(timecode(preview.outputTime))
                .monospacedDigit()
                .frame(width: 70, alignment: .trailing)

            Slider(value: Binding(get: { preview.currentTime }, set: { preview.seek(to: $0) }),
                   in: preview.range.start...max(preview.range.end, preview.range.start + 0.01))
                .disabled(!preview.isLoaded)

            Text(timecode(preview.outputDuration))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
        }
    }
}

func timecode(_ t: Double) -> String {
    let t = max(t, 0)
    let m = Int(t) / 60, s = Int(t) % 60, cs = Int((t - floor(t)) * 100)
    return String(format: "%d:%02d.%02d", m, s, cs)
}

struct ExportButtons: View {
    @EnvironmentObject var model: AppModel

    private var disabled: Bool {
        if case .rendering = model.phase { return true }
        return model.project == nil || model.isBusy
    }

    var body: some View {
        Button { model.export(to: .clipboard) } label: { Label("Copy Video", systemImage: "doc.on.clipboard") }
            .help("Render and copy the video to the clipboard (⇧⌘C)")
            .disabled(disabled)
        Button { model.showExportSheet = true } label: { Label("Export…", systemImage: "square.and.arrow.up") }
            .buttonStyle(.borderedProminent)
            .help("Choose the output size and format, then export (⌘E)")
            .disabled(disabled)
    }
}

/// Export dialog: output size, codec and frame rate, then save to a file or copy to the clipboard.
struct ExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export").font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Picker("Size", selection: outputPreset) {
                    Text("1080p  (1920 × 1080)").tag("1080p")
                    Text("1440p  (2560 × 1440)").tag("1440p")
                    Text("4K  (3840 × 2160)").tag("4k")
                    Text("Vertical  (1080 × 1920)").tag("vertical")
                }
                Picker("Frame rate", selection: $model.settings.fps) {
                    Text("30 fps").tag(30.0)
                    Text("60 fps").tag(60.0)
                }
                Picker("Format", selection: $model.settings.codec) {
                    Text("H.264 (most compatible)").tag("h264")
                    Text("HEVC (smaller files)").tag("hevc")
                }
                LabeledContent("Length") {
                    Text(timecode(model.preview.outputDuration)).monospacedDigit()
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    dismiss()
                    model.export(to: .clipboard)
                } label: { Label("Copy to Clipboard", systemImage: "doc.on.clipboard") }
                Button {
                    dismiss()
                    // Let the sheet close before the save panel opens.
                    DispatchQueue.main.async { model.chooseExportFile() }
                } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 440)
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
}
