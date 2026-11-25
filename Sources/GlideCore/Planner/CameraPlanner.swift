import Foundation

/// Axis-aligned rect in source pixels.
public struct PixelRect: Codable, Equatable {
    public var minX, minY, maxX, maxY: Double
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public init(point x: Double, _ y: Double) { self.init(minX: x, minY: y, maxX: x, maxY: y) }
    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var midX: Double { (minX + maxX) / 2 }
    public var midY: Double { (minY + maxY) / 2 }
    public func union(_ o: PixelRect) -> PixelRect {
        PixelRect(minX: min(minX, o.minX), minY: min(minY, o.minY), maxX: max(maxX, o.maxX), maxY: max(maxY, o.maxY))
    }
}

public struct ActivityPoint: Equatable {
    public enum Kind: String { case click, scroll, key, drag }
    public var t: Double
    public var kind: Kind
    /// A point (zero-size) or a focus rect.
    public var rect: PixelRect
}

public struct ZoomSegment: Codable, Equatable, Identifiable {
    public var id: String
    /// Follow the cursor inside the viewport (deadzone) after `firstEvent`; otherwise hold `center`.
    public var follow: Bool
    /// Time of the first / last activity in the segment.
    public var firstEvent: Double
    public var lastEvent: Double
    /// Zoom-in begins at `start` (= firstEvent − leadIn) and holds until `end` (= lastEvent + holdAfter).
    public var start: Double
    public var end: Double
    /// Activity bounding box (unpadded).
    public var bounds: PixelRect
    public var centerX: Double
    public var centerY: Double
    public var scale: Double

    public init(id: String = UUID().uuidString, follow: Bool = true, firstEvent: Double, lastEvent: Double,
                start: Double, end: Double, bounds: PixelRect, centerX: Double, centerY: Double, scale: Double) {
        self.id = id; self.follow = follow
        self.firstEvent = firstEvent; self.lastEvent = lastEvent; self.start = start; self.end = end
        self.bounds = bounds; self.centerX = centerX; self.centerY = centerY; self.scale = scale
    }

    /// A user-defined zoom: zooms in from `start`, zooms out from `end`.
    public static func manual(id: String = UUID().uuidString, start: Double, end: Double, scale: Double,
                              centerX: Double, centerY: Double, follow: Bool, settings: RenderSettings) -> ZoomSegment {
        let first = min(start + settings.leadIn, end)
        let last = max(first, end - settings.holdAfter)
        return ZoomSegment(id: id, follow: follow, firstEvent: first, lastEvent: last, start: start, end: max(end, start),
                           bounds: PixelRect(point: centerX, centerY), centerX: centerX, centerY: centerY, scale: scale)
    }

    /// Re-derives the internal timing after `start`/`end` were edited.
    public func retimed(start: Double, end: Double, settings: RenderSettings) -> ZoomSegment {
        var s = ZoomSegment.manual(id: id, start: start, end: end, scale: scale, centerX: centerX, centerY: centerY,
                                   follow: follow, settings: settings)
        s.bounds = bounds
        return s
    }

    /// A copy with all its times multiplied by `k` (recording time ↔ timeline time).
    public func timeScaled(by k: Double) -> ZoomSegment {
        guard k != 1 else { return self }
        var s = self
        s.firstEvent *= k; s.lastEvent *= k; s.start *= k; s.end *= k
        return s
    }

    /// A copy moved by (dx, dy) pixels.
    public func translated(dx: Double, dy: Double) -> ZoomSegment {
        guard dx != 0 || dy != 0 else { return self }
        var s = self
        s.centerX += dx; s.centerY += dy
        s.bounds = PixelRect(minX: bounds.minX + dx, minY: bounds.minY + dy, maxX: bounds.maxX + dx, maxY: bounds.maxY + dy)
        return s
    }
}

public struct CameraPlan {
    /// Zoom segments in effect, in recording time.
    public var segments: [ZoomSegment]
    /// The tracks run on *timeline* time (recording time / `speed`), so springs, lead-in and hold
    /// feel the same at any clip speed. Use `camera(at:)` / `cursor(at:)` with recording time.
    public var camera: CameraTrack
    public var cursor: CursorTrack
    /// The (pre-spring) target the camera chases; useful for debugging.
    public var target: CameraTrack
    public var speed: Double = 1
    /// The tracks are planned inside the crop; this is the crop's top-left in video pixels.
    public var originX = 0.0
    public var originY = 0.0
    /// Size of the crop the camera moves within (nil = the whole video).
    public var cropWidth: Double? = nil
    public var cropHeight: Double? = nil

    /// Camera and cursor in video pixels.
    public func camera(at recordingTime: Double) -> CameraState {
        var c = camera.sample(at: recordingTime / speed)
        c.centerX += originX; c.centerY += originY
        return c
    }
    public func cursor(at recordingTime: Double) -> (x: Double, y: Double) {
        let c = cursor.sample(at: recordingTime / speed)
        return (c.x + originX, c.y + originY)
    }
}

public enum CameraPlanner {
    public static let rate = 240.0

    // MARK: Activity

    public static func activityPoints(events: EventLog, screenWidth W: Double, screenHeight H: Double) -> [ActivityPoint] {
        let raw = RawCursorPath(events: events)
        var pts: [ActivityPoint] = []
        let focus = events.focusRects ?? []
        let downs = events.clicks.filter { $0.phase == "down" }

        for c in downs {
            var r = PixelRect(point: c.x, c.y)
            // Use the AX element bounds when it is a reasonably sized element containing the click.
            if let f = focus.min(by: { abs($0.t - c.t) < abs($1.t - c.t) }), abs(f.t - c.t) < 0.15,
               f.w > 0, f.h > 0, f.w < W * 0.5, f.h < H * 0.5,
               c.x >= f.x - 2, c.x <= f.x + f.w + 2, c.y >= f.y - 2, c.y <= f.y + f.h + 2 {
                r = r.union(PixelRect(minX: f.x, minY: f.y, maxX: f.x + f.w, maxY: f.y + f.h))
            }
            pts.append(ActivityPoint(t: c.t, kind: .click, rect: r))
        }
        for s in events.scrolls {
            pts.append(ActivityPoint(t: s.t, kind: .scroll, rect: PixelRect(point: s.x, s.y)))
        }
        for k in events.keys where k.kind != "modifier" {
            // Position = the last click before the key (the caret is usually there), else the cursor.
            let p: (x: Double, y: Double)
            if let last = downs.last(where: { $0.t <= k.t }) { p = (last.x, last.y) } else { p = raw.position(at: k.t) }
            pts.append(ActivityPoint(t: k.t, kind: .key, rect: PixelRect(point: p.x, p.y)))
        }
        // Drags: mouse samples while the left button is held, every 0.1 s.
        let lefts = events.clicks.filter { $0.button == "left" }
        var downAt: Double?
        for c in lefts {
            if c.phase == "down" { downAt = c.t; continue }
            guard let d = downAt else { continue }
            downAt = nil
            var t = d + 0.1
            while t < c.t {
                let p = raw.position(at: t)
                let dp = raw.position(at: d)
                if hypot(p.x - dp.x, p.y - dp.y) > 8 {
                    pts.append(ActivityPoint(t: t, kind: .drag, rect: PixelRect(point: p.x, p.y)))
                }
                t += 0.1
            }
        }
        return pts.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
    }

    // MARK: Segments

    /// The zoom that fits `rect` padded by `padding × W` on each side.
    static func fitScale(_ rect: PixelRect, W: Double, H: Double, settings: RenderSettings) -> Double {
        let pad = settings.padding * W
        let rw = rect.width + 2 * pad, rh = rect.height + 2 * pad
        return min(W / rw, H / rh)
    }

    public static func segments(points: [ActivityPoint], screenWidth W: Double, screenHeight H: Double,
                                settings: RenderSettings) -> [ZoomSegment] {
        var out: [ZoomSegment] = []
        var cur: (first: Double, last: Double, bounds: PixelRect)?

        func finish() {
            guard let c = cur else { return }
            let s = min(max(fitScale(c.bounds, W: W, H: H, settings: settings), 1.0), max(settings.maxZoom, 1.0))
            let center = clampCenter(x: c.bounds.midX, y: c.bounds.midY, scale: s, W: W, H: H)
            out.append(ZoomSegment(id: String(format: "auto-%.3f", c.first), follow: true, firstEvent: c.first, lastEvent: c.last,
                                   start: max(0, c.first - settings.leadIn), end: c.last + settings.holdAfter,
                                   bounds: c.bounds, centerX: center.x, centerY: center.y, scale: s))
        }

        for p in points {
            if let c = cur, p.t - c.last <= settings.mergeGap {
                let merged = c.bounds.union(p.rect)
                if fitScale(merged, W: W, H: H, settings: settings) >= settings.minZoom {
                    cur = (c.first, p.t, merged)
                    continue
                }
            }
            finish()
            cur = (p.t, p.t, p.rect)
        }
        finish()
        return EditOperations.normalized(out, settings: settings)
    }

    // MARK: Geometry

    /// Clamps a viewport center so the viewport stays inside the screen.
    public static func clampCenter(x: Double, y: Double, scale: Double, W: Double, H: Double) -> (x: Double, y: Double) {
        let s = max(scale, 1.0)
        let hw = W / (2 * s), hh = H / (2 * s)
        return (min(max(x, hw), W - hw), min(max(y, hh), H - hh))
    }

    // MARK: Plan

    /// `manualSegments`, when non-nil, replaces automatic segmentation (user-edited zooms).
    public static func plan(events: EventLog, screenWidth W: Double, screenHeight H: Double,
                            duration: Double, settings: RenderSettings,
                            manualSegments: [ZoomSegment]? = nil) -> CameraPlan {
        let events = events.onScreen(width: W, height: H)
        let cursor = CursorSmoother.smooth(events: events, duration: duration, settings: settings)
        let n = TrackIndex.gridCount(duration: duration, rate: rate)
        let dt = 1.0 / rate

        let segs: [ZoomSegment]
        if let manual = manualSegments {
            segs = manual.filter { $0.end > $0.start }.sorted { $0.start < $1.start }.map { s in
                var s = s
                s.scale = min(max(s.scale, 1.0), 8.0)
                let c = clampCenter(x: s.centerX, y: s.centerY, scale: s.scale, W: W, H: H)
                s.centerX = c.x; s.centerY = c.y
                return s
            }
        } else {
            segs = settings.autoZoom
            ? EditOperations.normalized(segments(points: activityPoints(events: events, screenWidth: W, screenHeight: H),
                                                 screenWidth: W, screenHeight: H, settings: settings),
                                        settings: settings, duration: duration)
            : []
        }

        // Active interval per segment: [start, holdEnd). Pan directly to the next segment when it
        // follows soon enough; otherwise return to 1.0 after `end`.
        var holdEnd = segs.map(\.end)
        for k in 0..<segs.count where k + 1 < segs.count {
            if segs[k + 1].firstEvent - segs[k].lastEvent <= settings.zoomOutGap {
                holdEnd[k] = max(segs[k].end, segs[k + 1].start)
            }
        }

        // Target track, with deadzone follow inside a segment.
        var tx = [Double](repeating: W / 2, count: n)
        var ty = [Double](repeating: H / 2, count: n)
        var ts = [Double](repeating: 1, count: n)
        var k = 0
        var active = -1
        var follow = (x: 0.0, y: 0.0)
        for i in 0..<n {
            let t = Double(i) * dt
            // The latest segment that has started wins (segments are time-ordered and later ones
            // end later), if it has not ended yet.
            while k < segs.count && segs[k].start <= t { k += 1 }
            let idx = (k > 0 && t < holdEnd[k - 1]) ? k - 1 : -1
            if idx != active {
                active = idx
                if idx >= 0 { follow = (segs[idx].centerX, segs[idx].centerY) }
            }
            guard idx >= 0 else { continue }
            let seg = segs[idx]
            let s = seg.scale
            if seg.follow && t >= seg.firstEvent && !cursor.isEmpty {
                let c = cursor.sample(at: t)
                let safeW = W / s * settings.safeArea / 2
                let safeH = H / s * settings.safeArea / 2
                if c.x > follow.x + safeW { follow.x = c.x - safeW }
                if c.x < follow.x - safeW { follow.x = c.x + safeW }
                if c.y > follow.y + safeH { follow.y = c.y - safeH }
                if c.y < follow.y - safeH { follow.y = c.y + safeH }
                follow = clampCenter(x: follow.x, y: follow.y, scale: s, W: W, H: H)
            }
            tx[i] = follow.x; ty[i] = follow.y; ts[i] = s
        }

        // Spring simulation in (cx, cy, log s).
        var sx = CriticalSpring(x: tx[0]), sy = CriticalSpring(x: ty[0]), sl = CriticalSpring(x: log(ts[0]))
        var cx = [Double](repeating: 0, count: n)
        var cy = [Double](repeating: 0, count: n)
        var cs = [Double](repeating: 1, count: n)
        for i in 0..<n {
            if i > 0 {
                sx.step(target: tx[i], omega: settings.panOmega, dt: dt)
                sy.step(target: ty[i], omega: settings.panOmega, dt: dt)
                sl.step(target: log(ts[i]), omega: settings.zoomOmega, dt: dt)
            }
            if sl.x < 0 { sl.x = 0; sl.v = max(sl.v, 0) }
            let s = exp(sl.x)
            let c = clampCenter(x: sx.x, y: sy.x, scale: s, W: W, H: H)
            if c.x != sx.x { sx.x = c.x; sx.v = 0 }
            if c.y != sy.x { sy.x = c.y; sy.v = 0 }
            cx[i] = c.x; cy[i] = c.y; cs[i] = s
        }
        return CameraPlan(segments: segs,
                          camera: CameraTrack(rate: rate, cx: cx, cy: cy, scale: cs),
                          cursor: cursor,
                          target: CameraTrack(rate: rate, cx: tx, cy: ty, scale: ts))
    }
}
