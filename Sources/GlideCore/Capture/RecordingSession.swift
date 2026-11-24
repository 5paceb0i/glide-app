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
    public init() {}
}

/// Records one display (the one under the mouse) into a `.glide` project: raw screen without the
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

    public init(projectURL: URL, options: RecordingOptions = RecordingOptions()) {
        self.projectURL = projectURL
        self.options = options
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
            } catch {
                mic?.stop()
                throw error
            }
        }

        try events.start()
        let tracker = CursorTracker(directory: projectURL.appendingPathComponent("cursors"))
        cursors = tracker
        await MainActor.run { tracker.start() }
        do {
            try await screen.start(display: display, excludingApps: ownApps, width: pixelSize.w, height: pixelSize.h,
                                   url: projectURL.appendingPathComponent("screen.mov"), systemAudio: systemAudio)
        } catch {
            events.stop()
            mic?.stop()
            _ = await webcam?.stop()
            await MainActor.run { tracker.stop() }
            throw error
        }
        isRecording = true
    }

    /// Stops recording and writes the project. Returns the saved project.
    public func stop() async throws -> GlideProject {
        let endTime = CMClockGetTime(CMClockGetHostTimeClock())
        isRecording = false
        let result: (firstPTS: CMTime, frames: Int, dropped: Int)
        do {
            result = try await screen.stop(endTime: endTime)
        } catch {
            events.stop()
            mic?.stop()
            _ = await webcam?.stop()
            throw error
        }
        events.stop()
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
        var log = events.buildLog(origin: origin, duration: duration, mapper: mapper)
        log.cursors = cursors?.cursorEvents(origin: origin, duration: duration, scale: scale) ?? []

        var manifest = Manifest(displayID: displayID, displayX: displayFrame.minX, displayY: displayFrame.minY,
                                displayWidth: displayFrame.width, displayHeight: displayFrame.height, scaleFactor: scale,
                                videoWidth: pixelSize.w, videoHeight: pixelSize.h, fps: 60,
                                startHostTime: origin, duration: duration)
        manifest.audio = audio.isEmpty ? nil : audio
        manifest.webcam = webcamTrack
        let project = GlideProject(url: projectURL, manifest: manifest, events: log)
        try project.save(includeSettings: false)
        NSLog("Glide: recorded %.2fs, %d frames written, %d dropped; audio %@; webcam %d frames", duration, result.frames,
              result.dropped, audio.map(\.kind).joined(separator: "+"), webcam?.frames ?? 0)
        return project
    }
}
