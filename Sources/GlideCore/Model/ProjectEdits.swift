import Foundation

/// User edits on top of a recording. Stored as `edits.json`; absent = no edits.
public struct ProjectEdits: Codable, Equatable {
    public var version = 1
    /// Trim range in recording seconds. `trimEnd == nil` means "until the end".
    public var trimStart: Double = 0
    public var trimEnd: Double? = nil
    /// `nil` = automatic zooms from activity. Non-nil = exactly these zooms (the user edited them).
    public var zooms: [ZoomSegment]? = nil

    public init(trimStart: Double = 0, trimEnd: Double? = nil, zooms: [ZoomSegment]? = nil) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.zooms = zooms
    }

    public var isEmpty: Bool { self == ProjectEdits() }

    /// Clamped output range within a recording of `duration` seconds (at least one frame long).
    public func range(duration: Double, fps: Double = 60) -> (start: Double, end: Double) {
        let minLen = 1.0 / fps
        let s = min(max(trimStart, 0), max(duration - minLen, 0))
        let e = min(max(trimEnd ?? duration, s + minLen), duration)
        return (s, max(e, s + minLen))
    }
}

extension GlideProject {
    public var editsURL: URL { url.appendingPathComponent("edits.json") }

    public static func loadEdits(from url: URL) -> ProjectEdits {
        let file = url.appendingPathComponent("edits.json")
        guard let data = try? Data(contentsOf: file) else { return ProjectEdits() }
        do { return try JSONDecoder().decode(ProjectEdits.self, from: data) } catch {
            NSLog("Glide: ignoring unreadable edits.json: \(error)")
            return ProjectEdits()
        }
    }

    public func saveEdits() throws {
        if edits.isEmpty {
            try? FileManager.default.removeItem(at: editsURL)
            return
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(edits).write(to: editsURL, options: .atomic)
    }

    /// The zoom segments currently in effect: the user's, or the automatic ones.
    public func effectiveZooms(settings: RenderSettings) -> [ZoomSegment] {
        if let z = edits.zooms { return z }
        guard settings.autoZoom else { return [] }
        let W = Double(manifest.videoWidth), H = Double(manifest.videoHeight)
        let events = self.events.onScreen(width: W, height: H)
        let segs = CameraPlanner.segments(points: CameraPlanner.activityPoints(events: events, screenWidth: W, screenHeight: H),
                                          screenWidth: W, screenHeight: H, settings: settings)
        return EditOperations.normalized(segs, settings: settings, duration: manifest.duration)
    }

    public func plan(settings: RenderSettings) -> CameraPlan {
        CameraPlanner.plan(events: events, screenWidth: Double(manifest.videoWidth), screenHeight: Double(manifest.videoHeight),
                           duration: manifest.duration, settings: settings, manualSegments: edits.zooms)
    }
}
