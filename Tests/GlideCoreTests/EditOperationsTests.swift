import XCTest
@testable import GlideCore

final class EditOperationsTests: XCTestCase {
    let s = RenderSettings()
    func z(_ id: String, _ a: Double, _ b: Double) -> ZoomSegment {
        .manual(id: id, start: a, end: b, scale: 2, centerX: 100, centerY: 100, follow: true, settings: s)
    }

    func testMoveClampsToNeighbours() {
        let zs = [z("a", 1, 3), z("b", 5, 7), z("c", 9, 10)]
        var out = EditOperations.dragZoom(zs, id: "b", origin: zs[1], dStart: 10, dEnd: 10, duration: 12, settings: s)
        XCTAssertEqual(out[1].start, 7); XCTAssertEqual(out[1].end, 9) // stops at c
        out = EditOperations.dragZoom(zs, id: "b", origin: zs[1], dStart: -10, dEnd: -10, duration: 12, settings: s)
        XCTAssertEqual(out[1].start, 3); XCTAssertEqual(out[1].end, 5) // stops at a
        out = EditOperations.dragZoom(zs, id: "a", origin: zs[0], dStart: -5, dEnd: -5, duration: 12, settings: s)
        XCTAssertEqual(out[0].start, 0) // stops at 0
    }

    func testResizeKeepsMinimumLength() {
        let zs = [z("a", 1, 3)]
        var out = EditOperations.dragZoom(zs, id: "a", origin: zs[0], dStart: 5, dEnd: 0, duration: 12, settings: s)
        XCTAssertEqual(out[0].start, 3 - EditOperations.minZoomLength, accuracy: 1e-12)
        XCTAssertEqual(out[0].end, 3)
        out = EditOperations.dragZoom(zs, id: "a", origin: zs[0], dStart: 0, dEnd: 50, duration: 12, settings: s)
        XCTAssertEqual(out[0].end, 12)
        XCTAssertEqual(out[0].id, "a")
        XCTAssertEqual(out[0].firstEvent, 1 + s.leadIn, accuracy: 1e-12) // retimed
    }

    func testNewZoom() {
        let zs = [z("a", 1, 3), z("b", 4, 7)]
        XCTAssertNil(EditOperations.newZoom(in: zs, at: 2, duration: 10, scale: 2, center: (0, 0), settings: s)) // inside a
        let n = EditOperations.newZoom(in: zs, at: 3.2, duration: 10, scale: 2, center: (5, 6), settings: s)
        XCTAssertEqual(n?.start, 3.2); XCTAssertEqual(n?.end, 4) // shortened to fit before b
        XCTAssertNil(EditOperations.newZoom(in: zs, at: 3.85, duration: 10, scale: 2, center: (0, 0), settings: s)) // no room
        XCTAssertEqual(EditOperations.newZoom(in: zs, at: 9, duration: 10, scale: 2, center: (0, 0), settings: s)?.end, 10)
    }

    func testTrimClamps() {
        var e = EditOperations.trimmed(ProjectEdits(), start: 2, duration: 10)
        XCTAssertEqual(e.trimStart, 2)
        e = EditOperations.trimmed(e, end: 1, duration: 10)
        XCTAssertEqual(e.trimEnd!, 2 + EditOperations.minTrimLength, accuracy: 1e-12)
        e = EditOperations.trimmed(e, end: 99, duration: 10)
        XCTAssertNil(e.trimEnd) // back to "until the end"
        e = EditOperations.trimmed(e, start: -1, duration: 10)
        XCTAssertEqual(e.trimStart, 0)
    }

    func testHistoryGroupsDragsAndUndoes() {
        var h = EditHistory()
        var cur = ProjectEdits()
        // Discrete change.
        h.record(cur); cur.trimStart = 1
        // A drag with many intermediate states = one step.
        h.begin(cur)
        for v in stride(from: 1.1, through: 2.0, by: 0.1) { cur.trimStart = v }
        XCTAssertFalse(h.canUndo) // not while dragging
        XCTAssertTrue(h.end(cur))
        XCTAssertEqual(h.undoStack.count, 2)
        // A drag that changes nothing records nothing.
        h.begin(cur); XCTAssertFalse(h.end(cur))
        // Undo twice, redo once.
        cur = h.undo(cur)!; XCTAssertEqual(cur.trimStart, 1)
        cur = h.undo(cur)!; XCTAssertEqual(cur.trimStart, 0)
        XCTAssertNil(h.undo(cur))
        cur = h.redo(cur)!; XCTAssertEqual(cur.trimStart, 1)
        // A new edit clears redo.
        h.record(cur); cur.trimStart = 5
        XCTAssertFalse(h.canRedo)
    }
}

final class NormalizeTests: XCTestCase {
    let s = RenderSettings()
    func z(_ id: String, _ a: Double, _ b: Double) -> ZoomSegment {
        .manual(id: id, start: a, end: b, scale: 2, centerX: 100, centerY: 100, follow: true, settings: s)
    }

    func testOverlapsAreClampedAndSliversDropped() {
        let out = EditOperations.normalized([z("b", 4.80, 6.15), z("a", 4.73, 6.08), z("c", 7, 9), z("d", 8.5, 10)], settings: s)
        XCTAssertEqual(out.map(\.id), ["b", "c", "d"]) // "a" became 0.07 s long → dropped
        XCTAssertEqual(out[1].end, 8.5)                // c ends where d starts
        for (x, y) in zip(out, out.dropFirst()) { XCTAssertLessThanOrEqual(x.end, y.start) }
    }

    func testAutoSegmentsNeverOverlap() {
        // Clicks alternating between two far-apart spots (separate segments, close in time).
        var clicks: [ClickEvent] = []
        for i in 0..<6 {
            let t = 1.0 + Double(i) * 0.4
            clicks.append(ClickEvent(t: t, x: i % 2 == 0 ? 200 : 2600, y: i % 2 == 0 ? 200 : 1600))
        }
        let ev = EventLog(mouse: [MouseEvent(t: 0, x: 200, y: 200)], clicks: clicks)
        let segs = CameraPlanner.segments(points: CameraPlanner.activityPoints(events: ev, screenWidth: 2880, screenHeight: 1800),
                                          screenWidth: 2880, screenHeight: 1800, settings: s)
        XCTAssertFalse(segs.isEmpty)
        for (x, y) in zip(segs, segs.dropFirst()) { XCTAssertLessThanOrEqual(x.end, y.start + 1e-12) }
        XCTAssertTrue(segs.allSatisfy { $0.end - $0.start >= EditOperations.minZoomLength })
    }

    func testZoomsAreCutAtTheEndOfTheRecording() {
        let out = EditOperations.normalized([z("a", 2, 4), z("b", 10.63, 11.98), z("c", 11.3, 12.5)], settings: s, duration: 11.45)
        XCTAssertEqual(out.map(\.id), ["a", "b"]) // c starts 0.15 s before the end → too short, dropped
        XCTAssertEqual(out[1].end, 11.3)            // b ends where c started
        let single = EditOperations.normalized([z("b", 10.63, 11.98)], settings: s, duration: 11.45)
        XCTAssertEqual(single[0].end, 11.45)
    }
}
