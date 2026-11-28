import Foundation

/// Critically damped spring, integrated with the exact closed-form solution for a target held
/// constant over each step, so it is unconditionally stable at any ω and dt.
public struct CriticalSpring: Equatable {
    public var x: Double
    public var v: Double

    public init(x: Double, v: Double = 0) { self.x = x; self.v = v }

    public mutating func step(target: Double, omega: Double, dt: Double) {
        let y0 = x - target
        let e = exp(-omega * dt)
        let c = v + omega * y0
        x = target + (y0 + c * dt) * e
        v = (v - omega * c * dt) * e
    }
}

public struct CameraState: Equatable {
    /// Viewport center in source pixels.
    public var centerX: Double
    public var centerY: Double
    /// 1.0 = whole screen visible; 2.0 = half the width visible.
    public var scale: Double
    /// 0 = zoom inside a fixed frame, 1 = zoom the whole canvas; in between while blending.
    public var canvas: Double

    public init(centerX: Double, centerY: Double, scale: Double, canvas: Double = 0) {
        self.centerX = centerX; self.centerY = centerY; self.scale = scale; self.canvas = canvas
    }
}

/// Uniformly sampled tracks (default 240 Hz) starting at t = 0.
public struct CameraTrack: Equatable {
    public let rate: Double
    public var cx: [Double]
    public var cy: [Double]
    public var scale: [Double]
    /// Whole-canvas zoom amount 0…1 (empty = 0 throughout).
    public var canvas: [Double] = []

    public var count: Int { cx.count }

    public func sample(at t: Double) -> CameraState {
        let (i, f) = TrackIndex.locate(t, rate: rate, count: count)
        let j = min(i + 1, count - 1)
        // Interpolate scale in log space, like the simulation.
        let ls = log(scale[i]) + (log(scale[j]) - log(scale[i])) * f
        return CameraState(centerX: cx[i] + (cx[j] - cx[i]) * f,
                           centerY: cy[i] + (cy[j] - cy[i]) * f,
                           scale: exp(ls),
                           canvas: canvas.count == count ? canvas[i] + (canvas[j] - canvas[i]) * f : 0)
    }
}

public struct CursorTrack: Equatable {
    public let rate: Double
    public var x: [Double]
    public var y: [Double]

    public var isEmpty: Bool { x.isEmpty }

    public func sample(at t: Double) -> (x: Double, y: Double) {
        guard !x.isEmpty else { return (0, 0) }
        let (i, f) = TrackIndex.locate(t, rate: rate, count: x.count)
        let j = min(i + 1, x.count - 1)
        return (x[i] + (x[j] - x[i]) * f, y[i] + (y[j] - y[i]) * f)
    }
}

enum TrackIndex {
    static func locate(_ t: Double, rate: Double, count: Int) -> (Int, Double) {
        precondition(count > 0)
        let p = max(0, t * rate)
        let i = Int(p.rounded(.down))
        if i >= count - 1 { return (count - 1, 0) }
        return (i, p - Double(i))
    }

    static func gridCount(duration: Double, rate: Double) -> Int {
        Int((max(duration, 0) * rate).rounded(.up)) + 1
    }
}
