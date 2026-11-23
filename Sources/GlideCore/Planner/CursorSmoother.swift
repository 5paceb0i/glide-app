import Foundation

/// Raw cursor path (mouse samples + click positions) with linear interpolation.
public struct RawCursorPath {
    public let t: [Double]
    public let x: [Double]
    public let y: [Double]

    public init(events: EventLog) {
        var pts: [(Double, Double, Double)] = events.mouse.map { ($0.t, $0.x, $0.y) }
        pts += events.clicks.map { ($0.t, $0.x, $0.y) }
        pts += events.scrolls.map { ($0.t, $0.x, $0.y) }
        // Stable sort by time; at equal times clicks win (they are the ground truth).
        let sorted = pts.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element)
        t = sorted.map(\.0); x = sorted.map(\.1); y = sorted.map(\.2)
    }

    public var isEmpty: Bool { t.isEmpty }

    public func position(at time: Double) -> (x: Double, y: Double) {
        guard !t.isEmpty else { return (0, 0) }
        if time <= t[0] { return (x[0], y[0]) }
        if time >= t[t.count - 1] { return (x[x.count - 1], y[y.count - 1]) }
        // Last index with t <= time.
        var lo = 0, hi = t.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if t[mid] <= time { lo = mid } else { hi = mid }
        }
        let dt = t[hi] - t[lo]
        let f = dt > 0 ? (time - t[lo]) / dt : 1
        return (x[lo] + (x[hi] - x[lo]) * f, y[lo] + (y[hi] - y[lo]) * f)
    }
}

public enum CursorSmoother {
    public static let rate = 240.0

    public static func smooth(events: EventLog, duration: Double, settings: RenderSettings) -> CursorTrack {
        let raw = RawCursorPath(events: events)
        guard !raw.isEmpty else { return CursorTrack(rate: rate, x: [], y: []) }
        let n = TrackIndex.gridCount(duration: duration, rate: rate)
        let dt = 1.0 / rate
        var xs = [Double](repeating: 0, count: n)
        var ys = [Double](repeating: 0, count: n)
        let p0 = raw.position(at: 0)
        var sx = CriticalSpring(x: p0.x), sy = CriticalSpring(x: p0.y)
        for i in 0..<n {
            let t = Double(i) * dt
            let p = raw.position(at: t)
            if settings.cursorSmoothing {
                if i > 0 {
                    sx.step(target: p.x, omega: settings.cursorOmega, dt: dt)
                    sy.step(target: p.y, omega: settings.cursorOmega, dt: dt)
                }
                xs[i] = sx.x; ys[i] = sy.x
            } else {
                xs[i] = p.x; ys[i] = p.y
            }
        }
        guard settings.cursorSmoothing, settings.clickSnapWindow > 0 else { return CursorTrack(rate: rate, x: xs, y: ys) }

        // Clicks land exactly: blend toward the raw path around every click (down and up).
        let w = settings.clickSnapWindow
        var weight = [Double](repeating: 0, count: n)
        for c in events.clicks {
            let i0 = max(0, Int(((c.t - w) * rate).rounded(.down)))
            let i1 = min(n - 1, Int(((c.t + w) * rate).rounded(.up)))
            guard i0 <= i1 else { continue }
            for i in i0...i1 {
                // Full weight within one grid step of the click, so interpolation lands exactly on it.
                let d = max(0, abs(Double(i) * dt - c.t) - dt) / w
                let u = max(0, 1 - d)
                weight[i] = max(weight[i], u * u * (3 - 2 * u))
            }
        }
        for i in 0..<n where weight[i] > 0 {
            let p = raw.position(at: Double(i) * dt)
            xs[i] += (p.x - xs[i]) * weight[i]
            ys[i] += (p.y - ys[i]) * weight[i]
        }
        return CursorTrack(rate: rate, x: xs, y: ys)
    }
}
