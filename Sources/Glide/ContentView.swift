import AVKit
import GlideCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var exportBlocking = false
    /// The export finished and its flourish has played: the canvas shows the success toast.
    @State private var exportComplete = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.permissionsGranted {
                VStack(spacing: 0) {
                    // Separates the top bar from the editor.
                    Rectangle().fill(Theme.border).frame(height: 1)
                    HSplitView {
                        MainPane(success: exportComplete ? model.exportResult : nil)
                            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                        // Settings only make sense with a project open; the start screen gets the full width.
                        if model.project != nil {
                            SettingsPanel()
                                .overlay(alignment: .leading) { Rectangle().fill(Theme.border).frame(width: 1) }
                                .frame(minWidth: 300, idealWidth: 330, maxWidth: 400)
                        }
                    }
                }
                // While exporting, nothing underneath reacts at all (no clicks, hovers or cursors).
                .allowsHitTesting(!exportBlocking)
                .overlay { ExportOverlay(blocking: $exportBlocking, complete: $exportComplete) }
            } else {
                PermissionsView()
            }
        }
        .tint(Theme.accent)
        .background(Theme.surface)
        .toolbar { if model.permissionsGranted { WindowToolbar() } }
        .toolbarBackground(Theme.surface, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .background(WindowAccessor { model.attachMainWindow($0) })
        .sheet(isPresented: $model.showExportSheet) { ExportSheet().environmentObject(model).tint(Theme.accent) }
        .sheet(isPresented: $model.showCropSheet) { CropSheet().environmentObject(model).tint(Theme.accent) }
        .sheet(isPresented: $model.showProjectsSheet) { ProjectsSheet().environmentObject(model).tint(Theme.accent) }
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
    /// A finished export to confirm in a toast at the bottom of the canvas.
    let success: AppModel.ExportResult?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Theme.canvas
                if model.project != nil {
                    VStack(spacing: 0) {
                        CanvasBar()
                            .padding(.top, 12)
                        PreviewArea(preview: model.preview,
                                    aspect: Double(model.settings.outputWidth) / Double(model.settings.outputHeight))
                    }
                } else {
                    EmptyState()
                }
                NoticeToast(success: success)
            }
            if model.project != nil {
                Divider().overlay(Theme.border)
                VStack(spacing: 8) {
                    TransportBar(preview: model.preview)
                    EditorTimeline(preview: model.preview)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.surface)
            }
        }
    }
}

/// Export results and errors, shown briefly over the bottom of the preview (replaces the old
/// status bar). Errors stay until dismissed.
private struct NoticeToast: View {
    @EnvironmentObject var model: AppModel
    /// The finished export to confirm, once the export panel has gone.
    let success: AppModel.ExportResult?
    @State private var visible = false
    @State private var hideTask: Task<Void, Never>?

    private enum Message: Equatable {
        case error(String)
        case done(AppModel.ExportResult)
    }

    private var message: Message? {
        if case .failed(let msg) = model.phase { return .error(msg) }
        if let success { return .done(success) }
        return nil
    }

    var body: some View {
        VStack {
            Spacer()
            if visible, let m = message { toast(m).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .padding(.bottom, 16)
        .onChange(of: message) { _, _ in show() }
    }

    @ViewBuilder private func toast(_ m: Message) -> some View {
        HStack(spacing: 12) {
            switch m {
            case .error(let text):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(Theme.record)
                Text(text).font(.system(size: 13)).lineLimit(2).truncationMode(.middle)
            case .done(let r):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.accent)
                Text(r.toClipboard ? "Copied to clipboard" : "Export complete").font(.system(size: 13, weight: .medium))
                if !r.toClipboard {
                    Button { model.revealOutput() } label: { Label("Show in Folder", systemImage: "folder") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .regular))
                }
            }
            Button { close() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(size: 26))
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder({
            if case .error = m { return Theme.record.opacity(0.4) } else { return Theme.border }
        }()))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 5)
        .frame(maxWidth: 540)
    }

    private func show() {
        hideTask?.cancel()
        guard let m = message else { withAnimation(.easeOut(duration: 0.2)) { visible = false }; return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { visible = true }
        guard case .done = m else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.25)) { visible = false }
        if case .done = message { model.dismissExportResult() }
    }
}

/// The window's (unified) toolbar: recording and project actions on the left, the project name in
/// the middle, Finder / Copy / Export on the right.
private struct WindowToolbar: ToolbarContent {
    @EnvironmentObject var model: AppModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                if model.isRecording { Task { await model.stopRecording() } } else { model.showRecordingBar() }
            } label: {
                Label(model.isRecording ? "Stop" : "New Recording",
                      systemImage: model.isRecording ? "stop.fill" : "record.circle")
            }
            .buttonStyle(GlideButtonStyle(kind: .record))
            .disabled(model.phase == .starting || model.phase == .saving)
            .help(model.isRecording ? "Stop recording (⌘⇧2)" : "Choose what to record (⌘N)")

            Button { model.openProject() } label: { Label("Open", systemImage: "folder") }
                .buttonStyle(GlideButtonStyle(kind: .ghost))
                .disabled(model.isBusy)
                .help("Open a .glide project (⌘O)")

            if model.project != nil { DeleteProjectButton() }
        }
        ToolbarItem(placement: .principal) {
            if let p = model.project {
                ProjectTitle(url: p.url)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.project != nil {
                Button { model.revealOutput() } label: { Image(systemName: "folder") }
                    .buttonStyle(IconButtonStyle(size: 30))
                    .help("Show in Finder")
                ExportButtons()
            }
        }
    }
}

/// Deletes the open project permanently, after asking in a sheet styled like the export sheet.
private struct DeleteProjectButton: View {
    @EnvironmentObject var model: AppModel
    @State private var confirming = false

    var body: some View {
        Button { confirming = true } label: { Image(systemName: "trash") }
            .buttonStyle(IconButtonStyle(size: 30))
            .disabled(model.isBusy)
            .help("Delete this project")
            .sheet(isPresented: $confirming) {
                DeleteProjectSheet(name: model.project?.url.deletingPathExtension().lastPathComponent ?? "this project")
                    .environmentObject(model)
                    .tint(Theme.accent)
            }
    }
}

private struct DeleteProjectSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let name: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.record)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.record.opacity(0.15)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Delete project?").font(.system(size: 15, weight: .medium))
                    Text(name)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Text("The recording and all its edits are deleted permanently. This can't be undone. Exported videos are kept.")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)

            VStack(spacing: 12) {
                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.horizontal, -22)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .keyboardShortcut(.cancelAction)
                    Button {
                        dismiss()
                        model.deleteCurrentProject()
                    } label: { Label("Delete", systemImage: "trash") }
                        .buttonStyle(GlideButtonStyle(kind: .danger, size: .large))
                }
            }
        }
        .padding([.horizontal, .top], 22)
        .padding(.bottom, 12)
        .frame(width: 400)
        .background(Theme.surface)
        .focusEffectDisabled()
    }
}

/// The open project's name in the toolbar; click it to rename the project (↩ saves, ⎋ cancels).
private struct ProjectTitle: View {
    @EnvironmentObject var model: AppModel
    let url: URL
    @State private var editing = false
    @State private var text = ""
    @State private var hovering = false
    @State private var clickMonitor: Any?
    @FocusState private var focused: Bool

    private var name: String { url.deletingPathExtension().lastPathComponent }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "film").foregroundStyle(Theme.textMuted)
            if editing {
                TextField("Project name", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { stop() }
                    .onChange(of: focused) { _, f in if !f && editing { commit() } }
                    .frame(width: 300)
            } else {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "pencil")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textMuted)
                    .opacity(hovering ? 1 : 0)
            }
        }
        .font(.system(size: 12.5, weight: .regular))
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(editing ? Theme.raised : hovering ? Theme.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(editing ? Theme.accent : .clear))
        .frame(maxWidth: 340)
        .contentShape(Rectangle())
        .onTapGesture { if !editing { start() } }
        .hoverState($hovering)
        .help(editing ? "" : "Click to rename the project")
        .onChange(of: url) { _, _ in stop() }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in commit() }
    }

    private func start() {
        guard !model.isBusy else { return }
        text = name
        editing = true
        model.editingText = true
        DispatchQueue.main.async { focused = true }
        // A click anywhere but the text field (elsewhere in the window, or another window) saves and
        // ends editing. Clicks on non-focusable views don't take focus, so watch them directly.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
            let inField: Bool = {
                guard let root = e.window?.contentView?.superview, let hit = root.hitTest(e.locationInWindow) else { return false }
                return hit is NSText || hit is NSTextField || hit.superview is NSTextField
            }()
            if !inField { DispatchQueue.main.async { commit() } }
            return e
        }
    }

    /// Leaves editing without renaming.
    private func stop() {
        editing = false
        focused = false
        model.editingText = false
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    private func commit() {
        guard editing else { return }
        let new = text.trimmingCharacters(in: .whitespaces)
        stop()
        if !new.isEmpty && new != name { model.renameProject(at: url, to: new) }
    }
}

/// Shown when no project is open.
private struct EmptyState: View {
    @EnvironmentObject var model: AppModel
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: RecentProjects.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .scaleEffect(appeared ? 1 : 0.9)
            VStack(spacing: 6) {
                Text("Record something great")
                    .font(.system(size: 20, weight: .medium))
                Text("Pick a display or a window. Glide adds smooth zooms, a polished cursor and motion blur for you.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            HStack(spacing: 10) {
                Button { model.showRecordingBar() } label: { Label("New Recording", systemImage: "record.circle") }
                    .buttonStyle(GlideButtonStyle(kind: .record, size: .large))
                Button { model.openProject() } label: { Label("Open Project…", systemImage: "folder") }
                    .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
            }
            .padding(.top, 4)
            Text("⌘N to record · ⌘⇧2 to stop · saved to ~/Movies/Glide")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textMuted.opacity(0.8))
            RecentProjectsTable()
                .padding(.top, 24)
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 8)
        .onAppear { withAnimation(.easeOut(duration: 0.35)) { appeared = true } }
    }
}

/// Export progress and its result, over the whole window: while exporting, a scrim blocks the
/// editor and the panel sits in the middle; afterwards the canvas shows a success toast.
private struct ExportOverlay: View {
    @EnvironmentObject var model: AppModel
    /// True while the panel is up, so the window can switch off interaction underneath.
    @Binding var blocking: Bool
    /// When the export completed: drives the completion flourish.
    @State private var finishedAt: Date?
    /// After the flourish the panel goes away and a toast confirms the export.
    @Binding var complete: Bool

    private var exportProgress: Double? {
        if case .rendering(let p) = model.phase { return p }
        // Hold at 100 % while the flourish plays, then hand over to the toast.
        return finishedAt != nil && !complete && model.exportResult != nil ? 1 : nil
    }

    var body: some View {
        ZStack {
            if let p = exportProgress {
                // Blocks clicks, scrolls and hovers on everything underneath.
                Color.black.opacity(0.6)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .transition(.opacity)
                RenderProgress(progress: p, finishedAt: finishedAt)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: exportProgress == nil)
        .onChange(of: exportProgress == nil, initial: true) { _, idle in blocking = !idle }
        .onChange(of: model.phase) { old, new in
            if case .rendering = old, new == .ready {
                let start = Date()
                finishedAt = start
                complete = false
                Task {
                    try? await Task.sleep(for: .seconds(1.25)) // let the flourish play
                    if finishedAt == start { withAnimation(.easeOut(duration: 0.25)) { complete = true } }
                }
            } else if new == .ready {
                complete = true // nothing rendered (e.g. clipboard reuse): straight to the result
            } else {
                finishedAt = nil
                complete = false
            }
        }
    }
}

private struct RenderProgress: View {
    @EnvironmentObject var model: AppModel
    let progress: Double
    var finishedAt: Date? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Exporting").font(.system(size: 16, weight: .medium))
            ZStack(alignment: .bottomTrailing) {
                RaceNumber(progress: progress)
                    .offset(x: 2, y: 16) // the bar runs through the lower third of the digits
                DitherProgressBar(progress: progress, finishedAt: finishedAt)
                    .padding(.bottom, 8)
            }
            .padding(.top, -12) // the number's line box has empty space above the digits
            HStack {
                Spacer()
                Button("Cancel") { model.cancelExport() }
                    .disabled(finishedAt != nil)
                    .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
    }
}

/// Tools above the preview: crop (opens the crop modal) and canvas (the output shape and size).
private struct CanvasBar: View {
    @EnvironmentObject var model: AppModel
    @State private var showCanvas = false

    var body: some View {
        HStack(spacing: 8) {
            Button { model.showCropSheet = true } label: {
                Label(cropTitle, systemImage: "crop")
            }
            .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
            .help("Crop the recording")
            Button { showCanvas.toggle() } label: {
                Label(canvasTitle, systemImage: "aspectratio")
            }
            .buttonStyle(GlideButtonStyle(kind: .secondary, size: .small))
            .help("Canvas shape and export size")
            .popover(isPresented: $showCanvas, arrowEdge: .bottom) {
                CanvasPopover().environmentObject(model)
            }
        }
    }

    private var canvasTitle: String {
        let s = model.settings
        return "Canvas · \(s.canvasAspect?.id ?? "\(s.outputWidth) × \(s.outputHeight)")"
    }

    private var cropTitle: String {
        guard let c = model.edits.crop else { return "Crop" }
        return "Cropped · \(Int(c.width)) × \(Int(c.height))"
    }
}

/// Canvas shapes (output aspect ratios) and the export resolution, applied live to the preview.
private struct CanvasPopover: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Canvas")
                HStack(spacing: 6) {
                    ForEach(RenderSettings.canvasAspects, id: \.id) { a in
                        CanvasShapeTile(aspect: a, selected: model.settings.canvasAspect == a) {
                            model.settings.setCanvas(a)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Size")
                HStack(spacing: 6) {
                    ForEach(RenderSettings.resolutionTiers, id: \.shortSide) { t in
                        Chip(title: t.title, selected: model.settings.resolutionShortSide == t.shortSide
                                && model.settings.canvasAspect != nil) {
                            model.settings.setResolution(shortSide: t.shortSide)
                        }
                    }
                }
                Text("\(model.settings.outputWidth) × \(model.settings.outputHeight) px")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
                    .contentTransition(.numericText())
            }
        }
        .padding(14)
        .frame(width: 5 * 64 + 4 * 6 + 28)
        .focusEffectDisabled()
    }
}

/// One canvas shape: a small rectangle of the aspect ratio over its name.
private struct CanvasShapeTile: View {
    let aspect: RenderSettings.CanvasAspect
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(Theme.hoverAnimation) { action() }
        } label: {
            VStack(spacing: 6) {
                let box: CGFloat = 26
                let w = aspect.ratio >= 1 ? box : box * aspect.ratio
                let h = aspect.ratio >= 1 ? box / aspect.ratio : box
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(selected ? Theme.accent : Theme.textMuted, lineWidth: 1.5)
                    .frame(width: w, height: h)
                    .frame(width: box, height: box)
                VStack(spacing: 1) {
                    Text(aspect.id).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    Text(aspect.title).font(.system(size: 10)).foregroundStyle(Theme.textMuted)
                }
            }
            .frame(width: 64)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.accentSoft : hovering ? Theme.hover : Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .hoverState($hovering)
        .pointerCursor()
    }
}

private struct PreviewArea: View {
    @ObservedObject var preview: PreviewController
    let aspect: Double

    var body: some View {
        ZStack {
            PreviewView(controller: preview)
                .aspectRatio(aspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
                .opacity(preview.isLoaded ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: preview.isLoaded)
            if let err = preview.loadError {
                Text(err).foregroundStyle(Theme.record).padding()
            } else if !preview.isLoaded {
                ProgressView().controlSize(.small)
            }
        }
        .padding(24)
    }
}

struct TransportBar: View {
    @ObservedObject var preview: PreviewController
    @EnvironmentObject var model: AppModel
    @State private var hoveringPlay = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button { preview.skip(by: -5) } label: { Image(systemName: "backward.fill") }
                    .buttonStyle(IconButtonStyle(size: 28))
                    .disabled(!preview.isLoaded)
                    .help("Back 5 seconds")
                Button { preview.togglePlay() } label: {
                    Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Theme.accent.opacity(hoveringPlay ? 0.88 : 1)))
                        .shadow(color: Theme.accent.opacity(hoveringPlay ? 0.45 : 0.2), radius: hoveringPlay ? 8 : 4, y: 2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .hoverState($hoveringPlay)
                .pointerCursor()
                .keyboardShortcut(model.editingText ? nil : KeyboardShortcut(.space, modifiers: []))
                .disabled(!preview.isLoaded)
                .help(preview.isPlaying ? "Pause (Space)" : "Play (Space)")
                Button { preview.skip(by: 5) } label: { Image(systemName: "forward.fill") }
                    .buttonStyle(IconButtonStyle(size: 28))
                    .disabled(!preview.isLoaded)
                    .help("Forward 5 seconds")
            }

            HStack(spacing: 4) {
                Text(timecode(preview.outputTime)).foregroundStyle(.primary)
                Text("/").foregroundStyle(Theme.textMuted.opacity(0.6))
                Text(timecode(preview.outputDuration)).foregroundStyle(Theme.textMuted)
            }
            .font(.system(size: 12, weight: .regular).monospacedDigit())

            Slider(value: Binding(get: { preview.currentTime }, set: { preview.seek(to: $0) }),
                   in: preview.range.start...max(preview.range.end, preview.range.start + 0.01))
                .controlSize(.small)
                .pointerCursor()
                .disabled(!preview.isLoaded)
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
        Button { model.export(to: .clipboard) } label: { Label("Copy", systemImage: "doc.on.clipboard") }
            .buttonStyle(GlideButtonStyle(kind: .secondary))
            .help("Render and copy the video to the clipboard (⇧⌘C)")
            .disabled(disabled)
        Button { model.showExportSheet = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .buttonStyle(GlideButtonStyle(kind: .primary))
            .help("Choose the output size and format, then export (⌘E)")
            .disabled(disabled)
    }
}

/// Export dialog: output size, codec and frame rate, then save to a file or copy to the clipboard.
struct ExportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss


    private var canvasName: String {
        model.settings.canvasAspect.map { "\($0.title) \($0.id)" } ?? "Custom"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.accentSoft))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export video").font(.system(size: 15, weight: .medium))
                    Text("Length \(timecode(model.preview.outputDuration))")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Resolution · \(canvasName) canvas")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(RenderSettings.resolutionTiers, id: \.shortSide) { t in
                        let o = RenderSettings.outputSize(aspect: model.settings.canvasAspect ?? RenderSettings.canvasAspects[0],
                                                          shortSide: t.shortSide)
                        OptionTile(title: t.title, detail: "\(o.width) × \(o.height)",
                                   selected: model.settings.outputWidth == o.width && model.settings.outputHeight == o.height) {
                            model.settings.setResolution(shortSide: t.shortSide)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Frame rate")
                HStack(spacing: 8) {
                    OptionTile(title: "30 fps", detail: "Smaller files", width: 120, selected: model.settings.fps == 30) { model.settings.fps = 30 }
                    OptionTile(title: "60 fps", detail: "Smoothest", width: 120, selected: model.settings.fps == 60) { model.settings.fps = 60 }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Format")
                HStack(spacing: 8) {
                    OptionTile(title: "H.264", detail: "Most compatible", width: 120, selected: model.settings.codec == "h264") { model.settings.codec = "h264" }
                    OptionTile(title: "HEVC", detail: "Smaller files", width: 120, selected: model.settings.codec == "hevc") { model.settings.codec = "hevc" }
                }
            }
            .padding(.bottom, 8)

            VStack(spacing: 12) {
                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.horizontal, -22)
                HStack(spacing: 8) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button {
                        dismiss()
                        model.export(to: .clipboard)
                    } label: { Label("Copy to Clipboard", systemImage: "doc.on.clipboard") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                    Button {
                        dismiss()
                        // Let the sheet close before the save panel opens.
                        DispatchQueue.main.async { model.chooseExportFile() }
                    } label: { Label("Export", systemImage: "square.and.arrow.up") }
                        .buttonStyle(GlideButtonStyle(kind: .primary, size: .large))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding([.horizontal, .top], 22)
        .padding(.bottom, 12)
        .frame(width: 500)
        .background(Theme.surface)
        // No keyboard focus ring on the option tiles (selection is shown by the accent border).
        .focusEffectDisabled()
    }
}

struct SheetLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .medium))
            .tracking(0.6)
            .foregroundStyle(Theme.textMuted)
    }
}

/// Selectable option card (export dialog).
private struct OptionTile: View {
    let title: String
    let detail: String?
    /// Fixed width; nil fills the available width.
    var width: CGFloat? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(Theme.hoverAnimation) { action() }
        } label: {
            VStack(spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.textMuted)
                }
            }
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.accentSoft : hovering ? Theme.hover : Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .hoverState($hovering)
        .pointerCursor()
    }
}
