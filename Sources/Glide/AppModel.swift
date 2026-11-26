import AppKit
import AVFoundation
import GlideCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case saving
        case rendering(Double)
        case ready
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var settings: RenderSettings {
        didSet {
            persistSettings()
            if settings != oldValue {
                preview.update(settings: settings)
                refreshAutoZooms()
            }
        }
    }
    let preview = PreviewController()

    // Editing state (see EditingModel.swift)
    @Published var edits = ProjectEdits()
    @Published var autoZooms: [ZoomSegment] = []
    /// Waveforms of the project's audio tracks, by kind (loaded in the background on open).
    @Published var waveforms: [String: Waveform] = [:]
    @Published var selectedZoomID: String? {
        didSet { if selectedZoomID != nil { clipSelected = false } }
    }
    /// The clip (recording) is selected on the timeline: the inspector shows its speed.
    @Published var clipSelected = false
    @Published var canUndo = false
    @Published var canRedo = false
    var history = EditHistory()
    @Published var screenGranted = Permissions.screenRecording
    @Published var accessibilityGranted = Permissions.accessibility
    @Published var project: GlideProject?
    @Published var outputURL: URL?
    @Published var lastRenderSummary: String?
    /// The finished export, shown in the export panel until dismissed.
    @Published var exportResult: ExportResult?

    struct ExportResult: Equatable {
        let url: URL
        let toClipboard: Bool
    }

    func dismissExportResult() {
        exportResult = nil
        if phase == .ready { phase = .idle }
    }
    /// The export dialog (output size, codec, frame rate) is open.
    @Published var showExportSheet = false
    @Published var showCropSheet = false
    /// The last finished export and the inputs it was rendered from (to skip identical re-renders).
    var lastExport: (fingerprint: String, url: URL)?
    @Published var recordingStartedAt: Date?
    /// What to record besides the screen (remembered between launches).
    @Published var recordingOptions = RecordingOptions() {
        didSet { if let d = try? JSONEncoder().encode(recordingOptions) { UserDefaults.standard.set(d, forKey: Self.sourcesKey) } }
    }

    /// Recording bar mode: pick a display or a window (remembered).
    @Published var captureMode: CaptureMode = CaptureMode(rawValue: UserDefaults.standard.string(forKey: "captureMode") ?? "") ?? .display
    /// What the current recording captures (shown on the bar while recording).
    @Published var recordingLabel = ""
    @Published var recordingIsWindow = false
    let recordingBar = RecordingBarController()
    /// The editor window (once SwiftUI created it) and a way to reopen it after it was closed.
    weak var mainWindow: NSWindow?
    var openMainWindowAction: (() -> Void)?
    private var launched = false

    private var session: RecordingSession?
    var renderTask: Task<Void, Never>?
    private var hiddenWindows: [NSWindow] = []
    private let hotKey = HotKey()
    private static let settingsKey = "renderSettings"
    private static let sourcesKey = "recordingOptions"

    var isRecording: Bool { phase == .recording }
    var isBusy: Bool {
        switch phase {
        case .starting, .recording, .saving: return true
        default: return false
        }
    }
    var permissionsGranted: Bool { screenGranted && accessibilityGranted }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? RenderSettings.decode(from: data) {
            settings = s
        } else {
            settings = RenderSettings()
        }
        if let d = UserDefaults.standard.data(forKey: Self.sourcesKey), let o = try? JSONDecoder().decode(RecordingOptions.self, from: d) {
            recordingOptions = o
        }
        hotKey.action = { [weak self] in
            Task { @MainActor in await self?.stopRecording() }
        }
        installDeleteKeyMonitor()
    }

    /// Delete / forward-delete removes the selected zoom (unless a text field is being edited).
    private func installDeleteKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 51 || event.keyCode == 117,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(NSApp.keyWindow?.firstResponder is NSText) else { return event }
            let handled: Bool = MainActor.assumeIsolated {
                guard let self, let id = self.selectedZoomID, self.project != nil else { return false }
                self.deleteZoom(id: id)
                return true
            }
            return handled ? nil : event
        }
    }

    private func persistSettings() {
        if let data = try? settings.encoded() { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
    }

    func refreshPermissions() {
        screenGranted = Permissions.screenRecording
        accessibilityGranted = Permissions.accessibility
    }

    // MARK: Recording

    func toggleRecording() async {
        if isRecording { await stopRecording() } else if !isBusy { await startRecording() }
    }

    /// Records `target` (from the bar's overlays). Without a target (⌘R), the last one is used.
    func startRecording(target: CaptureTarget, label: String) async {
        recordingOptions.target = target
        recordingLabel = label
        await startRecording()
    }

    func startRecording() async {
        refreshPermissions()
        guard permissionsGranted else {
            phase = .failed("Grant Screen Recording and Accessibility first.")
            recordingBar.hide()
            showMainWindow()
            return
        }
        renderTask?.cancel()
        preview.pause()
        phase = .starting
        recordingBar.updateOverlays(model: self)
        hideWindows()
        // Give the window server a moment to actually remove our windows.
        try? await Task.sleep(nanoseconds: 250_000_000)
        // A recorded window should be in front, ready to use.
        recordingIsWindow = false
        if case .window(let id) = recordingOptions.target {
            recordingIsWindow = true
            if let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
               let pid = info[kCGWindowOwnerPID as String] as? pid_t {
                NSRunningApplication(processIdentifier: pid)?.activate()
                if recordingLabel.isEmpty { recordingLabel = info[kCGWindowOwnerName as String] as? String ?? "Window" }
            }
        } else if recordingLabel.isEmpty {
            recordingLabel = "Display"
        }
        // Devices that lost permission (or were unplugged) are skipped rather than failing the recording.
        var options = recordingOptions
        if options.microphone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { options.microphone = false }
        if options.camera && AVCaptureDevice.authorizationStatus(for: .video) != .authorized { options.camera = false }
        let session = RecordingSession(projectURL: RecordingSession.defaultProjectURL(), options: options)
        do {
            try await session.start()
            self.session = session
            recordingStartedAt = Date()
            phase = .recording
            hotKey.register()
            if !recordingBar.isVisible { recordingBar.show(model: self, activate: false) }
        } catch {
            phase = .failed("Could not start recording: \(Self.describe(error))")
            recordingLabel = ""
            restoreWindows()
            if recordingBar.isVisible { recordingBar.updateOverlays(model: self) } else { showMainWindow() }
        }
    }

    func stopRecording() async {
        guard phase == .recording, let session else { return }
        hotKey.unregister()
        phase = .saving
        do {
            let project = try await session.stop()
            self.session = nil
            recordingStartedAt = nil
            recordingLabel = ""
            restoreWindows()
            phase = .idle
            recordingBar.hide()
            openInEditor(project)
            showMainWindow()
        } catch {
            self.session = nil
            recordingStartedAt = nil
            restoreWindows()
            phase = .failed("Saving the recording failed: \(Self.describe(error))")
            recordingBar.hide()
            showMainWindow()
        }
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = RecordingSession.defaultProjectURL().deletingLastPathComponent()
        panel.prompt = "Open"
        panel.message = "Choose a .glide project folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(at: url)
    }

    func openProject(at url: URL) {
        do {
            openInEditor(try GlideProject.load(from: url))
        } catch {
            phase = .failed("Could not open project: \(error)")
        }
    }

    func openInEditor(_ project: GlideProject) {
        var project = project
        // Older edits may contain overlapping zooms or zooms past the end; clean them up once (not an undo step).
        if let z = project.edits.zooms {
            let fixed = EditOperations.normalized(z, settings: settings, duration: project.manifest.duration)
            if fixed != z {
                project.edits.zooms = fixed
                try? project.saveEdits()
            }
        }
        self.project = project
        RecentProjects.noteOpened(project.url)
        outputURL = nil
        exportResult = nil
        resetEditingState(edits: project.edits)
        if case .failed = phase { phase = .idle }
        preview.load(project: project, settings: settings)
        loadWaveforms(project)
    }

    private func loadWaveforms(_ project: GlideProject) {
        waveforms = [:]
        let url = project.url
        let tracks = project.manifest.audioTracks.map { ($0.kind, project.fileURL($0), $0.startTime) }
        Task.detached(priority: .utility) {
            var result: [String: Waveform] = [:]
            for (kind, file, start) in tracks {
                if let w = try? Waveform.load(url: file, startTime: start) { result[kind] = w }
            }
            let loaded = result
            await MainActor.run {
                if self.project?.url == url { self.waveforms = loaded }
            }
        }
    }

    func revealOutput() {
        if let url = outputURL ?? project?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Windows

    private func hideWindows() {
        hiddenWindows = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
        hiddenWindows.forEach { $0.orderOut(nil) }
    }

    private func restoreWindows() {
        hiddenWindows.forEach { $0.makeKeyAndOrderFront(nil) }
        hiddenWindows = []
        NSApp.activate(ignoringOtherApps: true)
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            w.alphaValue = 1
            w.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
    }

    var mainWindowVisible: Bool { mainWindow?.isVisible ?? false }

    /// Called when the editor window appears. On launch, the app opens to the recording bar alone.
    func attachMainWindow(_ w: NSWindow) {
        mainWindow = w
        // The title bar (with the unified toolbar in it) takes the panel colour: one surface.
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.backgroundColor = Theme.surfaceNS
        guard !launched else { return }
        launched = true
        refreshPermissions()
        guard permissionsGranted else { return } // the window shows the permissions screen
        w.alphaValue = 0
        DispatchQueue.main.async {
            w.orderOut(nil)
            w.alphaValue = 1
        }
        showRecordingBar()
    }

    // MARK: Recording bar

    func showRecordingBar() {
        refreshPermissions()
        guard permissionsGranted else {
            phase = .failed("Grant Screen Recording and Accessibility first.")
            showMainWindow()
            return
        }
        if case .failed = phase { phase = .idle }
        recordingBar.show(model: self)
    }

    /// Closing the bar without recording returns to the editor (unless it is already open).
    func hideRecordingBar() {
        recordingBar.hide()
        if case .failed = phase { phase = .idle }
        if !mainWindowVisible { showMainWindow() }
    }

    func setCaptureMode(_ mode: CaptureMode) {
        captureMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "captureMode")
        recordingBar.updateOverlays(model: self)
    }

    static func describe(_ error: Error) -> String {
        if case GlideError.message(let m) = error { return m }
        return error.localizedDescription
    }

    // MARK: Recording sources

    func setMicrophone(enabled: Bool) {
        requestAccess(.audio, enabled: enabled) { self.recordingOptions.microphone = $0 }
    }

    func setCamera(enabled: Bool) {
        requestAccess(.video, enabled: enabled) { self.recordingOptions.camera = $0 }
    }

    /// Turning a device on asks for permission first; if it is denied, points to System Settings.
    private func requestAccess(_ type: AVMediaType, enabled: Bool, apply: @escaping (Bool) -> Void) {
        guard enabled else { apply(false); return }
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized:
            apply(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: type) { ok in
                Task { @MainActor in apply(ok) }
            }
        default:
            apply(false)
            let what = type == .audio ? "Microphone" : "Camera"
            phase = .failed("Glide doesn't have \(what) access. Turn it on in System Settings › Privacy & Security › \(what).")
            let anchor = type == .audio ? "Privacy_Microphone" : "Privacy_Camera"
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
        }
    }
}
