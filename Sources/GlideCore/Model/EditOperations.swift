import Foundation

/// Pure editing operations on `ProjectEdits` (used by the app's timeline; unit-tested here).
public enum EditOperations {
    public static let minZoomLength = 0.3
    public static let minTrimLength = 0.25

    /// Moves (`dStart == dEnd`) or resizes one zoom relative to `origin` (its state when the drag
    /// began) without overlapping its neighbours or leaving [0, duration]. Returns the new list, sorted.
    public static func dragZoom(_ zooms: [ZoomSegment], id: String, origin: ZoomSegment, dStart: Double, dEnd: Double,
                                duration: Double, settings: RenderSettings) -> [ZoomSegment] {
        var zs = zooms.sorted { $0.start < $1.start }
        guard let i = zs.firstIndex(where: { $0.id == id }) else { return zs }
        let lo = min(i > 0 ? zs[i - 1].end : 0, origin.start)
        let hi = max(i + 1 < zs.count ? zs[i + 1].start : duration, origin.end)
        var s = origin.start, e = origin.end
        if dStart != 0 && dEnd != 0 { // move
            let len = origin.end - origin.start
            s = min(max(origin.start + dStart, lo), hi - len)
            e = s + len
        } else if dStart != 0 {
            s = min(max(origin.start + dStart, lo), e - minZoomLength)
        } else if dEnd != 0 {
            e = max(min(origin.end + dEnd, hi), s + minZoomLength)
        }
        zs[i] = origin.retimed(start: s, end: e, settings: settings)
        return zs
    }

    /// A new zoom at `t` (`length` s, or up to the next zoom). Nil if `t` is inside a zoom or there's no room.
    public static func newZoom(in zooms: [ZoomSegment], at t: Double, duration: Double, scale: Double,
                               center: (x: Double, y: Double), length: Double = 2, settings: RenderSettings) -> ZoomSegment? {
        if zooms.contains(where: { t >= $0.start && t <= $0.end }) { return nil }
        let next = zooms.filter { $0.start > t }.map(\.start).min() ?? duration
        let end = min(t + length, next)
        guard end - t >= minZoomLength else { return nil }
        return .manual(start: t, end: end, scale: scale, centerX: center.x, centerY: center.y, follow: true, settings: settings)
    }

    public static func trimmed(_ e: ProjectEdits, start: Double? = nil, end: Double? = nil, duration: Double) -> ProjectEdits {
        var e = e
        if let start { e.trimStart = min(max(start, 0), (e.trimEnd ?? duration) - minTrimLength) }
        if let end {
            let v = min(max(end, e.trimStart + minTrimLength), duration)
            e.trimEnd = v >= duration - 1e-3 ? nil : v
        }
        if e.trimStart < 1e-3 { e.trimStart = 0 }
        return e
    }
}

/// Undo/redo of whole `ProjectEdits` snapshots. A drag is one step: `begin` … `end`.
public struct EditHistory {
    public private(set) var undoStack: [ProjectEdits] = []
    public private(set) var redoStack: [ProjectEdits] = []
    private var interactiveBase: ProjectEdits?
    public var limit = 200

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty && interactiveBase == nil }
    public var canRedo: Bool { !redoStack.isEmpty && interactiveBase == nil }
    public var isInteracting: Bool { interactiveBase != nil }

    /// Records `before` as an undo step (for a discrete change).
    public mutating func record(_ before: ProjectEdits) {
        undoStack.append(before)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack = []
    }

    public mutating func begin(_ current: ProjectEdits) {
        if interactiveBase == nil { interactiveBase = current }
    }

    /// Ends an interaction; returns true if it changed anything (and was recorded).
    @discardableResult
    public mutating func end(_ current: ProjectEdits) -> Bool {
        guard let base = interactiveBase else { return false }
        interactiveBase = nil
        guard base != current else { return false }
        record(base)
        return true
    }

    public mutating func undo(_ current: ProjectEdits) -> ProjectEdits? {
        guard canUndo, let prev = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return prev
    }

    public mutating func redo(_ current: ProjectEdits) -> ProjectEdits? {
        guard canRedo, let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}

extension EditOperations {
    /// Makes a zoom list non-overlapping in time: sorted by start, each zoom ends no later than the
    /// next one starts, and slivers shorter than `minZoomLength` are dropped. The camera already lets
    /// the later zoom take over at its start, so this only changes what the timeline shows (apart
    /// from removing zooms too short to have a visible effect).
    /// With `duration`, zooms are also cut off at the end of the recording.
    public static func normalized(_ zooms: [ZoomSegment], settings: RenderSettings, duration: Double? = nil) -> [ZoomSegment] {
        let sorted = zooms.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var out: [ZoomSegment] = []
        for (i, z) in sorted.enumerated() {
            var seg = z
            var limit = duration ?? .infinity
            if i + 1 < sorted.count { limit = min(limit, sorted[i + 1].start) }
            if seg.end > limit {
                seg.end = limit
                seg.lastEvent = min(seg.lastEvent, seg.end)
                seg.firstEvent = min(seg.firstEvent, seg.lastEvent)
            }
            if seg.end - seg.start >= minZoomLength { out.append(seg) }
        }
        return out
    }
}
