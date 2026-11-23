import AppKit
import GlideCore
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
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
    @Published var selectedZoomID: String?
    @Published var canUndo = false
    @Published var canRedo = false
    var history = EditHistory()
    @Published var screenGranted = Permissions.screenRecording
    @Published var accessibilityGranted = Permissions.accessibility
    @Published var project: GlideProject?
    @Published var outputURL: URL?
    @Published var outputVersion = 0
    @Published var lastRenderSummary: String?
    @Published var recordingStartedAt: Date?

    private var session: RecordingSession?
    private var renderTask: Task<Void, Never>?
    private var hiddenWindows: [NSWindow] = []
    private let hotKey = HotKey()
    private static let settingsKey = "renderSettings"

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
        hotKey.action = { [weak self] in
            Task { @MainActor in await self?.stopRecording() }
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

    func startRecording() async {
        refreshPermissions()
        guard permissionsGranted else {
            phase = .failed("Grant Screen Recording and Accessibility first.")
            showMainWindow()
            return
        }
        renderTask?.cancel()
        preview.pause()
        phase = .starting
        hideWindows()
        // Give the window server a moment to actually remove our windows.
        try? await Task.sleep(nanoseconds: 250_000_000)
        let session = RecordingSession(projectURL: RecordingSession.defaultProjectURL())
        do {
            try await session.start()
            self.session = session
            recordingStartedAt = Date()
            phase = .recording
            hotKey.register()
        } catch {
            phase = .failed("Could not start recording: \(error)")
            restoreWindows()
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
            restoreWindows()
            phase = .idle
            openInEditor(project)
        } catch {
            self.session = nil
            recordingStartedAt = nil
            restoreWindows()
            phase = .failed("Saving the recording failed: \(error)")
        }
    }

    // MARK: Rendering

    func render() {
        guard let project, !isBusy else { return }
        renderTask?.cancel()
        let settings = self.settings
        let out = project.url.appendingPathComponent("render.mp4")
        phase = .rendering(0)
        renderTask = Task.detached(priority: .userInitiated) { [self] in
            do {
                try settings.encoded().write(to: project.settingsURL, options: .atomic)
                let stats = try await Exporter.export(project: project, settings: settings, to: out, progress: { p in
                    Task { @MainActor in
                        if case .rendering = self.phase { self.phase = .rendering(p) }
                    }
                }, isCancelled: { Task.isCancelled })
                await MainActor.run {
                    self.outputURL = out
                    self.outputVersion += 1
                    self.lastRenderSummary = String(format: "%d frames · %.1fs · rendered in %.1fs (%.1f× real time)",
                                                    stats.frames, stats.duration, stats.wallSeconds, stats.realtimeFactor)
                    self.phase = .ready
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self.phase = .failed("Render failed: \(error)") }
            }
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
        do {
            openInEditor(try GlideProject.load(from: url))
        } catch {
            phase = .failed("Could not open project: \(error)")
        }
    }

    func openInEditor(_ project: GlideProject) {
        self.project = project
        outputURL = nil
        resetEditingState(edits: project.edits)
        if case .failed = phase { phase = .idle }
        preview.load(project: project, settings: settings)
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
        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
}
