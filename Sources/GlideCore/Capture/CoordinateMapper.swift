import CoreGraphics
import Foundation

/// Maps global display points (top-left origin, as in `CGEvent.location` and `CGDisplayBounds`)
/// to source-video pixels of one display.
public struct CoordinateMapper: Equatable {
    /// Display frame in global points, top-left origin.
    public var displayFrame: CGRect
    /// Source pixels per point.
    public var scale: Double

    public init(displayFrame: CGRect, scale: Double) {
        self.displayFrame = displayFrame
        self.scale = scale
    }

    public init(manifest m: Manifest) {
        self.init(displayFrame: CGRect(x: m.displayX, y: m.displayY, width: m.displayWidth, height: m.displayHeight),
                  scale: m.scaleFactor)
    }

    public func toSource(_ p: CGPoint) -> (x: Double, y: Double) {
        ((Double(p.x) - Double(displayFrame.minX)) * scale, (Double(p.y) - Double(displayFrame.minY)) * scale)
    }

    public func toSource(rect r: CGRect) -> (x: Double, y: Double, w: Double, h: Double) {
        let o = toSource(r.origin)
        return (o.x, o.y, Double(r.width) * scale, Double(r.height) * scale)
    }

    public func toGlobal(x: Double, y: Double) -> CGPoint {
        CGPoint(x: x / scale + Double(displayFrame.minX), y: y / scale + Double(displayFrame.minY))
    }
}
