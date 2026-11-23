import AppKit
import CoreMedia
import ScreenCaptureKit

/// Records one display (the one under the mouse) into a `.glide` project: raw screen without the
/// cursor, the input event log and cursor sprites, all on the host clock.
public final class RecordingSession {
    public let projectURL: URL
    public private(set) var isRecording = false

    private let screen = ScreenRecorder()
    private let events = EventRecorder()
    private var cursors: CursorTracker?
    private var displayID: CGDirectDisplayID = 0
    private var displayFrame = CGRect.zero
    private var scale = 1.0
    private var pixelSize = (w: 0, h: 0)

    public init(projectURL: URL) {
        self.projectURL = projectURL
    }

    public static func defaultProjectURL(date: Date = Date()) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        return movies.appendingPathComponent("Glide/Recording \(f.string(from: date)).glide", isDirectory: true)
    }

    public func start() async throws {
        guard Permissions.screenRecording else {
            throw GlideError.message("Glide needs the Screen Recording permission.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mouse = CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(mouse) })
            ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else {
            throw GlideError.message("No display available to record.")
        }
        displayID = display.displayID
        displayFrame = CGDisplayBounds(displayID)
        if let mode = CGDisplayCopyDisplayMode(displayID), displayFrame.width > 0 {
            pixelSize = (mode.pixelWidth, mode.pixelHeight)
            scale = Double(mode.pixelWidth) / Double(displayFrame.width)
        } else {
            scale = 2
            pixelSize = (Int(displayFrame.width * 2), Int(displayFrame.height * 2))
        }

        try GlideProject.createDirectories(at: projectURL)
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }

        try events.start()
        let tracker = CursorTracker(directory: projectURL.appendingPathComponent("cursors"))
        cursors = tracker
        await MainActor.run { tracker.start() }
        do {
            try await screen.start(display: display, excludingApps: ownApps, width: pixelSize.w, height: pixelSize.h,
                                   url: projectURL.appendingPathComponent("screen.mov"))
        } catch {
            events.stop()
            await MainActor.run { tracker.stop() }
            throw error
        }
        isRecording = true
    }

    /// Stops recording and writes the project. Returns the saved project.
    public func stop() async throws -> GlideProject {
        let endTime = CMClockGetTime(CMClockGetHostTimeClock())
        isRecording = false
        let result = try await screen.stop(endTime: endTime)
        events.stop()
        if let cursors { await MainActor.run { cursors.stop() } }

        let origin = result.firstPTS.seconds
        let duration = max(endTime.seconds - origin, 1.0 / 60.0)
        let mapper = CoordinateMapper(displayFrame: displayFrame, scale: scale)
        var log = events.buildLog(origin: origin, duration: duration, mapper: mapper)
        log.cursors = cursors?.cursorEvents(origin: origin, duration: duration, scale: scale) ?? []

        let manifest = Manifest(displayID: displayID, displayX: displayFrame.minX, displayY: displayFrame.minY,
                                displayWidth: displayFrame.width, displayHeight: displayFrame.height, scaleFactor: scale,
                                videoWidth: pixelSize.w, videoHeight: pixelSize.h, fps: 60,
                                startHostTime: origin, duration: duration)
        let project = GlideProject(url: projectURL, manifest: manifest, events: log)
        try project.save(includeSettings: false)
        NSLog("Glide: recorded %.2fs, %d frames written, %d dropped", duration, result.frames, result.dropped)
        return project
    }
}
