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
    /// Zoom the whole canvas (true) or inside a fixed frame (false); nil = the `zoomCanvas` setting.
    public var zoomCanvas: Bool? = nil

    /// Whether this zoom magnifies the whole canvas.
    public func zoomsCanvas(_ settings: RenderSettings) -> Bool { zoomCanvas ?? settings.zoomCanvas }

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
        s.zoomCanvas = zoomCanvas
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
    /// The tracks are planned inside the camera area (the crop, or the whole canvas with
    /// `zoomCanvas`); this is the area's top-left in video pixels.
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

    /// Clamps a viewport center so a viewport of `rect` / scale stays inside `rect`.
    public static func clampCenter(x: Double, y: Double, scale: Double, in r: PixelRect) -> (x: Double, y: Double) {
        let s = max(scale, 1.0)
        let hw = r.width / (2 * s), hh = r.height / (2 * s)
        return (min(max(x, r.minX + hw), r.maxX - hw), min(max(y, r.minY + hh), r.maxY - hh))
    }

    /// `manualSegments`, when non-nil, replaces automatic segmentation (user-edited zooms).
    /// The screen (0…W, 0…H) is the area a whole-canvas zoom moves in; `fixedRect` (default: the
    /// whole screen) is the area of a fixed-frame zoom. Zooms use `canvasDefault` unless they say.
    public static func plan(events: EventLog, screenWidth W: Double, screenHeight H: Double,
                            duration: Double, settings: RenderSettings,
                            manualSegments: [ZoomSegment]? = nil,
                            fixedRect: PixelRect? = nil, canvasDefault: Bool = true) -> CameraPlan {
        let full = PixelRect(minX: 0, minY: 0, maxX: W, maxY: H)
        let fixed = fixedRect ?? full
        /// The area the camera moves in at canvas amount `m`.
        func region(_ m: Double) -> PixelRect {
            let m = min(max(m, 0), 1)
            return PixelRect(minX: fixed.minX + (full.minX - fixed.minX) * m, minY: fixed.minY + (full.minY - fixed.minY) * m,
                             maxX: fixed.maxX + (full.maxX - fixed.maxX) * m, maxY: fixed.maxY + (full.maxY - fixed.maxY) * m)
        }
        func mode(_ s: ZoomSegment) -> Double { (s.zoomCanvas ?? canvasDefault) ? 1 : 0 }

        let events = events.onScreen(width: W, height: H)
        let cursor = CursorSmoother.smooth(events: events, duration: duration, settings: settings)
        let n = TrackIndex.gridCount(duration: duration, rate: rate)
        let dt = 1.0 / rate

        let segs: [ZoomSegment]
        if let manual = manualSegments {
            segs = manual.filter { $0.end > $0.start }.sorted { $0.start < $1.start }.map { s in
                var s = s
                s.scale = min(max(s.scale, 1.0), 8.0)
                let c = clampCenter(x: s.centerX, y: s.centerY, scale: s.scale, in: region(mode(s)))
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

        // Target track, with deadzone follow inside a segment. The canvas amount holds the last
        // zoom's mode between zooms, so a zoom-out keeps its look (at 1× both modes are identical).
        let home = region(segs.first.map(mode) ?? (canvasDefault ? 1 : 0))
        var tx = [Double](repeating: home.midX, count: n)
        var ty = [Double](repeating: home.midY, count: n)
        var ts = [Double](repeating: 1, count: n)
        var tm = [Double](repeating: segs.first.map(mode) ?? (canvasDefault ? 1 : 0), count: n)
        var k = 0
        var active = -1
        var follow = (x: 0.0, y: 0.0)
        var lastMode = tm.first ?? 0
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
            guard idx >= 0 else {
                let r = region(lastMode)
                tx[i] = r.midX; ty[i] = r.midY; tm[i] = lastMode
                continue
            }
            let seg = segs[idx]
            let s = seg.scale
            lastMode = mode(seg)
            let r = region(lastMode)
            if seg.follow && t >= seg.firstEvent && !cursor.isEmpty {
                let c = cursor.sample(at: t)
                let safeW = r.width / s * settings.safeArea / 2
                let safeH = r.height / s * settings.safeArea / 2
                if c.x > follow.x + safeW { follow.x = c.x - safeW }
                if c.x < follow.x - safeW { follow.x = c.x + safeW }
                if c.y > follow.y + safeH { follow.y = c.y - safeH }
                if c.y < follow.y - safeH { follow.y = c.y + safeH }
                follow = clampCenter(x: follow.x, y: follow.y, scale: s, in: r)
            }
            tx[i] = follow.x; ty[i] = follow.y; ts[i] = s; tm[i] = lastMode
        }

        // Spring simulation in (u, v, log s, canvas amount). The pan is simulated as a fraction of
        // the travel the viewport has at its scale: u = −1 is the left edge of the area, +1 the
        // right edge (v likewise). Holding u while the scale changes zooms about a fixed point, so
        // a zoom into a corner moves both axes together. (Springing the center in pixels and
        // clamping it made the clamped axis follow the slower zoom spring and the other the pan
        // spring: one axis arrived first.)
        /// Pan travel each side of the area's center at scale `s`.
        func travel(_ r: PixelRect, _ s: Double) -> (x: Double, y: Double) {
            let k = 1 - 1 / max(s, 1)
            return (r.width / 2 * k, r.height / 2 * k)
        }
        // Targets in travel fractions. At 1× there is no travel: hold the previous target.
        var tu = [Double](repeating: 0, count: n)
        var tv = [Double](repeating: 0, count: n)
        var last = (u: 0.0, v: 0.0)
        for i in 0..<n {
            let r = region(tm[i])
            let tr = travel(r, ts[i])
            if tr.x > 1e-6 { last.u = min(max((tx[i] - r.midX) / tr.x, -1), 1) }
            if tr.y > 1e-6 { last.v = min(max((ty[i] - r.midY) / tr.y, -1), 1) }
            tu[i] = last.u; tv[i] = last.v
        }
        var su = CriticalSpring(x: tu[0]), sv = CriticalSpring(x: tv[0]), sl = CriticalSpring(x: log(ts[0]))
        var sm = CriticalSpring(x: tm[0])
        var cx = [Double](repeating: 0, count: n)
        var cy = [Double](repeating: 0, count: n)
        var cs = [Double](repeating: 1, count: n)
        var cm = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if i > 0 {
                // At (almost) 1× the pan is invisible: jump to the target so the next zoom-in
                // starts from its own anchor instead of sliding over from the previous one.
                let atOne = sl.x < 1e-4
                sl.step(target: log(ts[i]), omega: settings.zoomOmega, dt: dt)
                sm.step(target: tm[i], omega: settings.zoomOmega, dt: dt)
                if atOne {
                    su = CriticalSpring(x: tu[i]); sv = CriticalSpring(x: tv[i])
                } else {
                    su.step(target: tu[i], omega: settings.panOmega, dt: dt)
                    sv.step(target: tv[i], omega: settings.panOmega, dt: dt)
                }
            }
            if sl.x < 0 { sl.x = 0; sl.v = max(sl.v, 0) }
            if abs(su.x) > 1 { su.x = min(max(su.x, -1), 1); su.v = 0 }
            if abs(sv.x) > 1 { sv.x = min(max(sv.x, -1), 1); sv.v = 0 }
            let m = min(max(sm.x, 0), 1)
            let s = exp(sl.x)
            let r = region(m)
            let tr = travel(r, s)
            cx[i] = r.midX + su.x * tr.x; cy[i] = r.midY + sv.x * tr.y; cs[i] = s; cm[i] = m
        }
        return CameraPlan(segments: segs,
                          camera: CameraTrack(rate: rate, cx: cx, cy: cy, scale: cs, canvas: cm),
                          cursor: cursor,
                          target: CameraTrack(rate: rate, cx: tx, cy: ty, scale: ts, canvas: tm))
    }
}
