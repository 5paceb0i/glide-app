import Foundation

/// Describes a recorded project. Stored as `manifest.json`.
public struct Manifest: Codable, Equatable {
    public var version: Int
    /// CGDirectDisplayID of the recorded display.
    public var displayID: UInt32
    /// Display frame in global display points, top-left origin (as returned by `CGDisplayBounds`).
    public var displayX: Double
    public var displayY: Double
    public var displayWidth: Double
    public var displayHeight: Double
    /// Source pixels per display point.
    public var scaleFactor: Double
    /// Size of `screen.mov` in pixels.
    public var videoWidth: Int
    public var videoHeight: Int
    /// Nominal capture rate (the stream itself is variable frame rate).
    public var fps: Double
    /// Host-clock time (seconds) of the first video frame. All event times are relative to it.
    public var startHostTime: Double
    /// Recording duration in seconds, from the first frame to stop.
    public var duration: Double
    public var colorSpace: String

    public init(version: Int = 1, displayID: UInt32, displayX: Double, displayY: Double,
                displayWidth: Double, displayHeight: Double, scaleFactor: Double,
                videoWidth: Int, videoHeight: Int, fps: Double = 60,
                startHostTime: Double, duration: Double, colorSpace: String = "sRGB") {
        self.version = version
        self.displayID = displayID
        self.displayX = displayX
        self.displayY = displayY
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.scaleFactor = scaleFactor
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.fps = fps
        self.startHostTime = startHostTime
        self.duration = duration
        self.colorSpace = colorSpace
    }
}
