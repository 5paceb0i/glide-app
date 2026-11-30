import Foundation

/// User edits on top of a recording. Stored as `edits.json`; absent = no edits.
public struct ProjectEdits: Codable, Equatable {
    public var version = 1
    /// Trim range in recording seconds. `trimEnd == nil` means "until the end".
    public var trimStart: Double = 0
    public var trimEnd: Double? = nil
    /// `nil` = automatic zooms from activity. Non-nil = exactly these zooms (the user edited them).
    public var zooms: [ZoomSegment]? = nil
    /// Playback speed of the clip (`nil` = 1×). Zoom times stay in recording time, so zooms stay
    /// attached to the content they frame; the camera is planned on the sped-up timeline.
    public var speed: Double? = nil
    /// Audio track volumes 0…`maxVolume` by kind ("system", "mic"); missing = 1. Relative to the
    /// track's levelling gain (`MediaTrack.gain`): 1 = the automatic level.
    public var volumes: [String: Double]? = nil
    /// Crop of the recording in video pixels (`nil` = the whole recording).
    public var crop: PixelRect? = nil

    public init(trimStart: Double = 0, trimEnd: Double? = nil, zooms: [ZoomSegment]? = nil, speed: Double? = nil,
                crop: PixelRect? = nil) {
        self.trimStart = trimStart
        self.trimEnd = trimEnd
        self.zooms = zooms
        self.speed = speed
        self.crop = crop
    }

    /// Highest volume: 300 % of the levelled track (soft-limited so it doesn't clip).
    public static let maxVolume = 3.0

    public func volume(_ kind: String) -> Double { min(max(volumes?[kind] ?? 1, 0), Self.maxVolume) }

    public mutating func setVolume(_ v: Double, for kind: String) {
        var m = volumes ?? [:]
        m[kind] = abs(v - 1) < 1e-6 ? nil : min(max(v, 0), Self.maxVolume)
        volumes = m.isEmpty ? nil : m
    }

    /// The speeds offered in the UI.
    public static let speedPresets: [Double] = [1, 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2, 2.5, 3]
    public static let speedRange: ClosedRange<Double> = 0.25...4

    /// Effective playback speed, clamped to `speedRange`.
    public var playbackSpeed: Double {
        guard let s = speed, s.isFinite else { return 1 }
        return min(max(s, Self.speedRange.lowerBound), Self.speedRange.upperBound)
    }

    /// Length of the exported video in seconds (trimmed range played at `playbackSpeed`).
    public func outputDuration(duration: Double, fps: Double = 60) -> Double {
        let r = range(duration: duration, fps: fps)
        return (r.end - r.start) / playbackSpeed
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

    /// The visible part of the recording in video pixels: the crop, validated, or the whole video.
    public var cropRect: PixelRect {
        let W = Double(manifest.videoWidth), H = Double(manifest.videoHeight)
        return Self.validCrop(edits.crop, videoWidth: W, videoHeight: H) ?? PixelRect(minX: 0, minY: 0, maxX: W, maxY: H)
    }

    /// `crop` clamped to the video and rounded to whole pixels; nil if absent or too small (< 16 px)
    /// or the whole video.
    public static func validCrop(_ crop: PixelRect?, videoWidth W: Double, videoHeight H: Double) -> PixelRect? {
        guard let c = crop else { return nil }
        let r = PixelRect(minX: min(max(c.minX, 0), W).rounded(), minY: min(max(c.minY, 0), H).rounded(),
                          maxX: min(max(c.maxX, 0), W).rounded(), maxY: min(max(c.maxY, 0), H).rounded())
        guard r.width >= 16, r.height >= 16 else { return nil }
        if r.minX == 0, r.minY == 0, r.maxX == W, r.maxY == H { return nil }
        return r
    }

    /// The area the camera moves within, in video pixels: the crop, or for a whole-canvas zoom
    /// (`canvas`, default the `zoomCanvas` setting) the whole output canvas (crop plus the padding
    /// around it), so zooming in magnifies background and frame too and a zoom near an edge eats
    /// into the padding.
    public func cameraRect(settings: RenderSettings, canvas: Bool? = nil) -> PixelRect {
        let crop = cropRect
        guard canvas ?? settings.zoomCanvas else { return crop }
        let l = CanvasLayout.compute(settings: settings, sourceWidth: crop.width, sourceHeight: crop.height)
        let k = crop.width / l.contentWidth // video px per canvas px
        return PixelRect(minX: crop.minX - l.contentX * k, minY: crop.minY - l.contentY * k,
                         maxX: crop.minX + (l.canvasWidth - l.contentX) * k, maxY: crop.minY + (l.canvasHeight - l.contentY) * k)
    }

    /// Events inside the crop, in coordinates local to `area` (top-left = 0, 0).
    private func plannerEvents(crop: PixelRect, area: PixelRect) -> EventLog {
        events.translated(dx: -crop.minX, dy: -crop.minY).onScreen(width: crop.width, height: crop.height)
            .translated(dx: crop.minX - area.minX, dy: crop.minY - area.minY)
    }

    /// The zoom segments currently in effect (recording time): the user's, or the automatic ones.
    /// Automatic zooms are found on the sped-up timeline, so lead-in, hold and merge gaps are in
    /// output seconds and the zooms adapt to the clip speed. They are fitted in the area of the
    /// `zoomCanvas` setting.
    public func effectiveZooms(settings: RenderSettings) -> [ZoomSegment] {
        if let z = edits.zooms { return z }
        guard settings.autoZoom else { return [] }
        let speed = edits.playbackSpeed
        // Planned inside the camera area (area-local coordinates), then moved back to video pixels.
        let crop = cropRect, area = cameraRect(settings: settings)
        let W = area.width, H = area.height
        let events = plannerEvents(crop: crop, area: area).timeScaled(by: 1 / speed)
        let segs = CameraPlanner.segments(points: CameraPlanner.activityPoints(events: events, screenWidth: W, screenHeight: H),
                                          screenWidth: W, screenHeight: H, settings: settings)
        return EditOperations.normalized(segs.map { $0.timeScaled(by: speed).translated(dx: area.minX, dy: area.minY) },
                                         settings: settings, duration: manifest.duration)
    }

    /// The camera plan. Its tracks run on timeline time (recording time / speed); see `CameraPlan`.
    public func plan(settings: RenderSettings) -> CameraPlan {
        let speed = edits.playbackSpeed
        // Planned inside the whole canvas (canvas-local coordinates), with the crop as the area of
        // fixed-frame zooms, so each zoom can use either mode; `origin` maps it back.
        let crop = cropRect, area = cameraRect(settings: settings, canvas: true)
        let local = plannerEvents(crop: crop, area: area).timeScaled(by: 1 / speed)
        let fixed = PixelRect(minX: crop.minX - area.minX, minY: crop.minY - area.minY,
                              maxX: crop.maxX - area.minX, maxY: crop.maxY - area.minY)
        var p = CameraPlanner.plan(events: local, screenWidth: area.width, screenHeight: area.height,
                                   duration: manifest.duration / speed, settings: settings,
                                   manualSegments: effectiveZooms(settings: settings)
                                       .map { $0.timeScaled(by: 1 / speed).translated(dx: -area.minX, dy: -area.minY) },
                                   fixedRect: fixed, canvasDefault: settings.zoomCanvas)
        if edits.crop != nil {
            // The cursor keeps moving outside the crop (where it's hidden) instead of sticking to its edge.
            let W = Double(manifest.videoWidth), H = Double(manifest.videoHeight)
            p.cursor = CursorSmoother.smooth(events: events.onScreen(width: W, height: H)
                                                .translated(dx: -area.minX, dy: -area.minY).timeScaled(by: 1 / speed),
                                             duration: manifest.duration / speed, settings: settings)
        }
        p.segments = p.segments.map { $0.timeScaled(by: speed).translated(dx: area.minX, dy: area.minY) }
        p.speed = speed
        p.originX = area.minX
        p.originY = area.minY
        if edits.crop != nil { p.cropWidth = crop.width; p.cropHeight = crop.height }
        return p
    }
}
