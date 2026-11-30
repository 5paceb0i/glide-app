import AppKit
import ScreenCaptureKit

/// What a recording captures: a whole display, or a single window (captured on its own, so other
/// windows covering it don't show and it can move around).
public enum CaptureTarget: Codable, Hashable {
    case display(UInt32)
    case window(UInt32)
    /// A fixed rectangle of one display.
    case area(CaptureArea)
}

/// A rectangle of a display to record, in global points (top-left origin, as `CGDisplayBounds`).
public struct CaptureArea: Codable, Hashable {
    public var display: UInt32
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(display: UInt32, rect: CGRect) {
        self.display = display
        x = Double(rect.minX); y = Double(rect.minY); width = Double(rect.width); height = Double(rect.height)
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Stored in the manifest: what was recorded.
public struct CaptureSourceInfo: Codable, Equatable {
    /// "display" | "window"
    public var kind: String
    /// Display name, or the window title.
    public var name: String?
    public var appName: String?
    public var bundleID: String?
    /// Window recordings: radius (source px) of the window's rounded corners, which are transparent
    /// in the capture. The renderer shows the background there instead of black.
    public var cornerRadius: Double?

    public init(kind: String, name: String? = nil, appName: String? = nil, bundleID: String? = nil, cornerRadius: Double? = nil) {
        self.kind = kind; self.name = name; self.appName = appName; self.bundleID = bundleID; self.cornerRadius = cornerRadius
    }
}

/// The displays and windows that can be recorded right now.
public struct CaptureChoices: Equatable {
    public struct Display: Identifiable, Hashable {
        public var id: UInt32
        public var name: String
        /// Global points, top-left origin.
        public var frame: CGRect
    }

    public struct Window: Identifiable, Hashable {
        public var id: UInt32
        public var title: String
        public var appName: String
        public var bundleID: String?
        public var pid: pid_t
        /// Global points, top-left origin.
        public var frame: CGRect
    }

    public var displays: [Display] = []
    /// Front to back.
    public var windows: [Window] = []

    public init(displays: [Display] = [], windows: [Window] = []) {
        self.displays = displays
        self.windows = windows
    }

    /// Apps whose windows are never offered (system UI layers).
    static let hiddenBundles: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter", "com.apple.notificationcenterui",
        "com.apple.Spotlight", "com.apple.systemuiserver", "com.apple.wallpaper.agent", "com.apple.screencaptureui",
    ]

    public static func load() async throws -> CaptureChoices {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let names = await MainActor.run { displayNames() }
        let displays = content.displays.map { d in
            Display(id: d.displayID, name: names[d.displayID] ?? "Display \(d.displayID)", frame: CGDisplayBounds(d.displayID))
        }
        .sorted { a, b in (a.id == CGMainDisplayID() ? 0 : 1, a.frame.minX) < (b.id == CGMainDisplayID() ? 0 : 1, b.frame.minX) }

        // SCShareableContent's order is unspecified; CGWindowList is front to back.
        var zOrder: [UInt32: Int] = [:]
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for (i, w) in list.enumerated() {
                if let n = w[kCGWindowNumber as String] as? UInt32 { zOrder[n] = i }
            }
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.compactMap { w -> Window? in
            guard w.isOnScreen, w.windowLayer == 0, w.frame.width >= 120, w.frame.height >= 80,
                  let app = w.owningApplication, app.processID != me,
                  !hiddenBundles.contains(app.bundleIdentifier) else { return nil }
            let appName = app.applicationName.isEmpty ? app.bundleIdentifier : app.applicationName
            return Window(id: w.windowID, title: w.title ?? "", appName: appName, bundleID: app.bundleIdentifier,
                          pid: app.processID, frame: w.frame)
        }
        .sorted { (zOrder[$0.id] ?? .max) < (zOrder[$1.id] ?? .max) }
        return CaptureChoices(displays: displays, windows: windows)
    }

    @MainActor public static func displayNames() -> [UInt32: String] {
        var out: [UInt32: String] = [:]
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                out[n.uint32Value] = s.localizedName
            }
        }
        return out
    }

    /// The display under the mouse pointer (falls back to the main display).
    public static func displayUnderMouse() -> UInt32 {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(mouse, 16, &ids, &count) == .success, count > 0 { return ids[0] }
        return CGMainDisplayID()
    }
}

/// Polls a window's frame (~30 Hz) while it is recorded, so the capture crop follows it and input
/// events can be mapped into the window's pixels even when it is moved or resized.
final class WindowFrameTracker {
    private let windowID: CGWindowID
    private let queue = DispatchQueue(label: "glide.capture.window-frame", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var frames: [(host: Double, rect: CGRect)] = []

    /// Called on the tracker's queue when the frame changes.
    var onChange: ((CGRect) -> Void)?

    init(windowID: CGWindowID) { self.windowID = windowID }

    static func frame(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let dict = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict as CFDictionary)
    }

    func start(initial: CGRect) {
        frames = [(EventRecorder.now(), initial)]
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 30.0)
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    private func poll() {
        guard let r = Self.frame(of: windowID) else { return }
        let host = EventRecorder.now()
        lock.lock()
        let changed = frames.last?.rect != r
        if changed { frames.append((host, r)) }
        lock.unlock()
        if changed { onChange?(r) }
    }

    func stop() -> [(host: Double, rect: CGRect)] {
        timer?.cancel()
        timer = nil
        queue.sync {}
        lock.lock(); defer { lock.unlock() }
        return frames
    }
}

/// Maps global points to source pixels for a window recording, following the window's frame over
/// time. The capture crop is set from the same mapping, so a resized window is fit into the (fixed)
/// video size, aspect kept, centered.
struct MovingWindowMapper {
    var frames: [(host: Double, rect: CGRect)]
    var videoWidth: Double
    var videoHeight: Double
    /// Display pixels per point. While the window is (about) its recorded size, capture is 1:1 at
    /// this scale, never resampled.
    var nativeScale: Double? = nil

    func mapper(at host: Double) -> CoordinateMapper {
        var rect = frames.first?.rect ?? CGRect(x: 0, y: 0, width: videoWidth, height: videoHeight)
        // Latest frame at or before `host` (frames are in time order).
        var lo = 0, hi = frames.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if frames[mid].host <= host { rect = frames[mid].rect; lo = mid + 1 } else { hi = mid - 1 }
        }
        return Self.mapper(windowFrame: rect, videoWidth: videoWidth, videoHeight: videoHeight, nativeScale: nativeScale)
    }

    /// The region of the screen (as a mapper: origin + px per point) that fills the video.
    /// - Window at (about) its recorded size: exactly `nativeScale`, top-left on the display's pixel
    ///   grid. Any scale other than exactly native resamples every pixel (1221 px squeezed into
    ///   a 1220 px video blurred 1× text badly).
    /// - Resized: fit inside the video, aspect kept, centered.
    static func mapper(windowFrame r: CGRect, videoWidth W: Double, videoHeight H: Double, nativeScale: Double? = nil) -> CoordinateMapper {
        let fit = min(W / max(Double(r.width), 1), H / max(Double(r.height), 1)) // px per point
        if let n = nativeScale, n > 0, abs(Double(r.width) * n - W) <= 2.5, abs(Double(r.height) * n - H) <= 2.5 {
            let x = (Double(r.minX) * n).rounded() / n, y = (Double(r.minY) * n).rounded() / n
            return CoordinateMapper(displayFrame: CGRect(x: x, y: y, width: W / n, height: H / n), scale: n)
        }
        let s = fit
        let ox = (W - Double(r.width) * s) / 2, oy = (H - Double(r.height) * s) / 2
        return CoordinateMapper(displayFrame: CGRect(x: Double(r.minX) - ox / s, y: Double(r.minY) - oy / s, width: W / s, height: H / s),
                                scale: s)
    }
}
