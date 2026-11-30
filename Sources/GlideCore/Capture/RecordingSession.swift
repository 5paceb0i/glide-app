import AVFoundation
import AppKit
import CoreMedia
import ScreenCaptureKit

/// What to record besides the screen.
public struct RecordingOptions: Codable, Equatable {
    public var systemAudio = true
    public var microphone = false
    /// nil = system default device.
    public var microphoneID: String? = nil
    public var camera = false
    public var cameraID: String? = nil
    /// What to capture. nil = the display under the mouse pointer.
    public var target: CaptureTarget? = nil
    public init() {}
}

/// Records one display or window (`RecordingOptions.target`) into a `.glide` project: raw screen without the
/// cursor, the input event log, cursor sprites, and optionally system audio, a microphone and a
/// webcam, all on the host clock.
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
    private let options: RecordingOptions
    /// Host time (s) of sample 0 of the audio files.
    private var audioAnchor = 0.0
    private var systemAudio: AudioTrackWriter?
    private var mic: MicRecorder?
    private var webcam: WebcamRecorder?
    private var windowTracker: WindowFrameTracker?
    /// Area recordings: the recorded rectangle (global points). Mapped like a window that never moves.
    private var areaFrame: CGRect?
    /// Window recordings: the display the window is captured from, and the current crop.
    private var captureDisplayFrame = CGRect.zero
    private var sourceRect: CGRect?
    /// Capture rate: the display's refresh rate, at most 60.
    private var fps = 60.0
    private var sourceInfo = CaptureSourceInfo(kind: "display")

    /// The webcam's capture session while recording (for a live preview), else nil.
    public var webcamSession: AVCaptureSession? { webcam?.session }

    public init(projectURL: URL, options: RecordingOptions = RecordingOptions()) {
        self.projectURL = projectURL
        self.options = options
    }

    /// ~/Movies/Glide/<name>.glide, named after what's recorded (window title or display name) and
    /// when, e.g. "github.com — Pull requests · GitHub — 2026-11-28 15.32". " (2)", " (3)"… keep it unique.
    public static func defaultProjectURL(source: String?, date: Date = Date()) -> URL {
        let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Glide")
        let base = projectName(source: source, date: date)
        var url = folder.appendingPathComponent(base + ".glide", isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n)).glide", isDirectory: true)
            n += 1
        }
        return url
    }

    /// Longest source part of a generated project name; the end (e.g. a long tab title) is cut.
    public static let maxSourceLength = 50

    /// "<source> — yyyy-MM-dd HH.mm": the source made safe for a file name and cut to
    /// `maxSourceLength`, or "Recording" when there is none.
    public static func projectName(source: String?, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let s = GlideProject.safeName(source ?? "", maxLength: maxSourceLength)
        return "\(s.isEmpty ? "Recording" : s) — \(f.string(from: date))"
    }

    public func start() async throws {
        guard Permissions.screenRecording else {
            throw GlideError.message("Glide needs the Screen Recording permission.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        var filter: SCContentFilter
        var window: SCWindow?
        if case .area(let area) = options.target {
            guard let display = content.displays.first(where: { $0.displayID == area.display }) else {
                throw GlideError.message("The display of the area you chose is no longer connected. Pick the area again.")
            }
            displayID = display.displayID
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let s = Double(filter.pointPixelScale)
            scale = s
            captureDisplayFrame = CGDisplayBounds(display.displayID)
            // Inside the display, on its pixel grid.
            var r = area.rect.intersection(captureDisplayFrame)
            guard r.width >= 16, r.height >= 16 else {
                throw GlideError.message("The area is outside its display. Pick the area again.")
            }
            r = CGRect(x: (Double(r.minX) * s).rounded() / s, y: (Double(r.minY) * s).rounded() / s,
                       width: Double(r.width), height: Double(r.height))
            pixelSize = (Self.even(Double(r.width) * s), Self.even(Double(r.height) * s))
            displayFrame = r
            areaFrame = r
            sourceRect = windowSourceRect(r)
            let names = await MainActor.run { CaptureChoices.displayNames() }
            sourceInfo = CaptureSourceInfo(kind: "area", name: names[displayID])
        } else if case .window(let id) = options.target {
            guard let w = content.windows.first(where: { $0.windowID == id }) else {
                throw GlideError.message("The window you chose is no longer open. Pick it again.")
            }
            window = w
            let center = CGPoint(x: w.frame.midX, y: w.frame.midY)
            guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(center) })
                ?? content.displays.first(where: { CGDisplayBounds($0.displayID).intersects(w.frame) })
                ?? content.displays.first else {
                throw GlideError.message("No display available to record.")
            }
            displayID = display.displayID
            // The whole display (minus Glide), cropped to the window. Any filter that names the window
            // (desktop-independent, or display-including-windows) makes macOS badge the window's
            // title bar as shared, and that badge is then in the recording.
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let s = Double(filter.pointPixelScale)
            scale = s
            pixelSize = (Self.even(Double(w.frame.width) * s), Self.even(Double(w.frame.height) * s))
            displayFrame = w.frame
            captureDisplayFrame = CGDisplayBounds(display.displayID)
            sourceRect = windowSourceRect(w.frame)
            // Window corners are rounded (~10 pt on macOS 14–15); the desktop behind them is masked out.
            sourceInfo = CaptureSourceInfo(kind: "window", name: w.title, appName: w.owningApplication?.applicationName,
                                           bundleID: w.owningApplication?.bundleIdentifier, cornerRadius: 11 * s)
        } else {
            var wanted = CaptureChoices.displayUnderMouse()
            if case .display(let id) = options.target { wanted = id }
            guard let display = content.displays.first(where: { $0.displayID == wanted })
                ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first else {
                throw GlideError.message("No display available to record.")
            }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            displayID = display.displayID
            displayFrame = CGDisplayBounds(displayID)
            if let mode = CGDisplayCopyDisplayMode(displayID), displayFrame.width > 0 {
                pixelSize = (mode.pixelWidth, mode.pixelHeight)
                scale = Double(mode.pixelWidth) / Double(displayFrame.width)
            } else {
                scale = 2
                pixelSize = (Int(displayFrame.width * 2), Int(displayFrame.height * 2))
            }
            let names = await MainActor.run { CaptureChoices.displayNames() }
            sourceInfo = CaptureSourceInfo(kind: "display", name: names[displayID])
        }

        fps = await MainActor.run { Self.refreshRate(of: displayID) }
        try GlideProject.createDirectories(at: projectURL)

        // Devices first (opening them is slow); their samples before the first screen frame are
        // simply at negative recording time.
        audioAnchor = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if options.systemAudio {
            systemAudio = try AudioTrackWriter(url: projectURL.appendingPathComponent("system-audio.caf"), anchorHostTime: audioAnchor)
        }
        if options.microphone {
            let w = try AudioTrackWriter(url: projectURL.appendingPathComponent("mic.caf"), anchorHostTime: audioAnchor)
            let m = try MicRecorder(deviceID: options.microphoneID, writer: w)
            m.start()
            mic = m
        }
        if options.camera {
            do {
                let c = try WebcamRecorder(deviceID: options.cameraID, url: projectURL.appendingPathComponent("webcam.mov"))
                c.start()
                webcam = c
                // Start the screen only once the camera shows a picture: otherwise the clip opens
                // with a black (warming-up) or missing webcam.
                await c.waitUntilReady()
            } catch {
                mic?.stop()
                throw error
            }
        }

        try events.start()
        if let window {
            let t = WindowFrameTracker(windowID: window.windowID)
            t.onChange = { [weak self] frame in
                guard let self else { return }
                self.screen.updateSourceRect(self.windowSourceRect(frame))
            }
            t.start(initial: window.frame)
            windowTracker = t
        }
        let tracker = CursorTracker(directory: projectURL.appendingPathComponent("cursors"))
        cursors = tracker
        await MainActor.run { tracker.start() }
        do {
            try await screen.start(filter: filter, sourceRect: sourceRect, width: pixelSize.w, height: pixelSize.h,
                                   fps: fps,
                                   url: projectURL.appendingPathComponent("screen.mov"), systemAudio: systemAudio)
        } catch {
            events.stop()
            _ = windowTracker?.stop()
            mic?.stop()
            _ = await webcam?.stop()
            await MainActor.run { tracker.stop() }
            throw error
        }
        isRecording = true
    }

    /// The crop (display-local points) that shows `frame` (global points) in the fixed-size video:
    /// 1:1 at native scale while it keeps its size, else fit + centered (same as `MovingWindowMapper`).
    private func windowSourceRect(_ frame: CGRect) -> CGRect {
        let m = MovingWindowMapper.mapper(windowFrame: frame, videoWidth: Double(pixelSize.w), videoHeight: Double(pixelSize.h),
                                          nativeScale: scale)
        return m.displayFrame.offsetBy(dx: -captureDisplayFrame.minX, dy: -captureDisplayFrame.minY)
    }

    /// Capture rate: the display's refresh rate, capped at 60 (exports are at most 60 fps, so more
    /// frames only cost disk space and encoder time); 60 if unknown.
    @MainActor static func refreshRate(of id: CGDirectDisplayID) -> Double {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        var hz = Double(screen?.maximumFramesPerSecond ?? 0)
        if hz <= 0 { hz = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0 }
        if hz <= 0 { hz = 60 }
        return min(max(hz.rounded(), 24), 60)
    }

    /// HEVC wants even dimensions.
    static func even(_ v: Double) -> Int { max(Int(v.rounded()) & ~1, 2) }

    /// Stops recording and writes the project. Returns the saved project.
    public func stop() async throws -> GlideProject {
        let endTime = CMClockGetTime(CMClockGetHostTimeClock())
        isRecording = false
        let result: (firstPTS: CMTime, frames: Int, dropped: Int)
        do {
            result = try await screen.stop(endTime: endTime)
        } catch {
            events.stop()
            _ = windowTracker?.stop()
            mic?.stop()
            _ = await webcam?.stop()
            throw error
        }
        events.stop()
        let windowFrames = windowTracker?.stop() ?? areaFrame.map { [(host: 0, rect: $0)] }
        mic?.stop()
        let webcamStart = await webcam?.stop()
        if let cursors { await MainActor.run { cursors.stop() } }

        let origin = result.firstPTS.seconds
        var audio: [MediaTrack] = []
        if let w = systemAudio, w.finish() {
            audio.append(MediaTrack(kind: "system", file: w.url.lastPathComponent, startTime: audioAnchor - origin,
                                    deviceName: "System Audio"))
        }
        if let m = mic, m.writer.finish() {
            audio.append(MediaTrack(kind: "mic", file: m.writer.url.lastPathComponent, startTime: audioAnchor - origin,
                                    deviceName: m.deviceName))
        }
        var webcamTrack: MediaTrack?
        if let c = webcam, let start = webcamStart {
            webcamTrack = MediaTrack(kind: "webcam", file: c.url.lastPathComponent, startTime: start.seconds - origin, deviceName: c.deviceName)
        }
        let duration = max(endTime.seconds - origin, 1.0 / 60.0)
        let mapper = CoordinateMapper(displayFrame: displayFrame, scale: scale)
        let moving = windowFrames.map { MovingWindowMapper(frames: $0, videoWidth: Double(pixelSize.w), videoHeight: Double(pixelSize.h),
                                                           nativeScale: scale) }
        var log = events.buildLog(origin: origin, duration: duration, mapper: mapper, window: moving)
        log.cursors = cursors?.cursorEvents(origin: origin, duration: duration, scale: scale) ?? []

        var manifest = Manifest(displayID: displayID, displayX: displayFrame.minX, displayY: displayFrame.minY,
                                displayWidth: displayFrame.width, displayHeight: displayFrame.height, scaleFactor: scale,
                                videoWidth: pixelSize.w, videoHeight: pixelSize.h, fps: fps,
                                startHostTime: origin, duration: duration)
        manifest.audio = audio.isEmpty ? nil : audio
        manifest.webcam = webcamTrack
        manifest.source = sourceInfo
        let project = GlideProject(url: projectURL, manifest: manifest, events: log)
        try project.save(includeSettings: false)
        NSLog("Glide: recorded %.2fs, %d frames written, %d dropped; audio %@; webcam %d frames (%d warm-up frames skipped)", duration, result.frames,
              result.dropped, audio.map(\.kind).joined(separator: "+"), webcam?.frames ?? 0, webcam?.droppedWarmUp ?? 0)
        return project
    }
}
