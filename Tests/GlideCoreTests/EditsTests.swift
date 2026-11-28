import XCTest
@testable import GlideCore

final class EditsTests: XCTestCase {
    let W = 2880.0, H = 1800.0

    func makeProject(events: EventLog, duration: Double, edits: ProjectEdits = ProjectEdits()) -> GlideProject {
        let m = Manifest(displayID: 1, displayX: 0, displayY: 0, displayWidth: W / 2, displayHeight: H / 2, scaleFactor: 2,
                         videoWidth: Int(W), videoHeight: Int(H), startHostTime: 0, duration: duration)
        return GlideProject(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("t.glide"),
                            manifest: m, events: events.sorted(), edits: edits)
    }

    func mouse(_ x: Double, _ y: Double, to t1: Double) -> [MouseEvent] {
        stride(from: 0, through: t1, by: 1.0 / 60).map { MouseEvent(t: $0, x: x, y: y) }
    }

    func testMaterializedAutoZoomsReproduceTheAutoPlan() {
        let ev = EventLog(mouse: mouse(700, 500, to: 10),
                          clicks: [ClickEvent(t: 2, x: 700, y: 500), ClickEvent(t: 6, x: 2400, y: 1500)])
        var p = makeProject(events: ev, duration: 10)
        let auto = p.plan(settings: RenderSettings())
        p.edits.zooms = p.effectiveZooms(settings: RenderSettings())
        XCTAssertEqual(p.edits.zooms?.count, 2)
        let manual = p.plan(settings: RenderSettings())
        XCTAssertEqual(auto.camera, manual.camera)
    }

    func testZoomCanvasPerZoom() {
        // Global setting off; the second zoom overrides it. The camera blends between the modes and
        // only the whole-canvas zoom may reach past the recording.
        var fixedFrame = RenderSettings(); fixedFrame.zoomCanvas = false
        let a = ZoomSegment.manual(start: 1, end: 3, scale: 2, centerX: W - 10, centerY: 10, follow: false, settings: fixedFrame)
        var b = ZoomSegment.manual(start: 6, end: 8, scale: 2, centerX: W - 10, centerY: 10, follow: false, settings: fixedFrame)
        b.zoomCanvas = true
        let p = makeProject(events: EventLog(mouse: []), duration: 10, edits: ProjectEdits(zooms: [a, b]))
        let plan = p.plan(settings: fixedFrame)
        let ca = plan.camera(at: 2.5), cb = plan.camera(at: 7.5)
        XCTAssertEqual(ca.canvas, 0, accuracy: 0.01); XCTAssertEqual(cb.canvas, 1, accuracy: 0.01)
        XCTAssertEqual(ca.centerX + W / 4, W, accuracy: 1) // fixed frame: viewport ends at the recording edge
        let area = p.cameraRect(settings: fixedFrame, canvas: true)
        XCTAssertEqual(cb.centerX + area.width / 4, area.maxX, accuracy: 1) // whole canvas: ends at the canvas edge
        XCTAssertGreaterThan(cb.centerX, ca.centerX)
        XCTAssertEqual(plan.camera(at: 0.5).canvas, 0, accuracy: 1e-9)
    }

    func testManualZoomFixedCenter() {
        // Cursor wanders far right; a non-following zoom must stay put.
        var m: [MouseEvent] = []
        for i in 0...600 { let t = Double(i) / 60; m.append(MouseEvent(t: t, x: 500 + t * 200, y: 900)) }
        let seg = ZoomSegment.manual(start: 1, end: 7, scale: 2, centerX: 1000, centerY: 900, follow: false, settings: RenderSettings())
        let p = makeProject(events: EventLog(mouse: m), duration: 10, edits: ProjectEdits(zooms: [seg]))
        var fixedFrame = RenderSettings(); fixedFrame.zoomCanvas = false
        let plan = p.plan(settings: fixedFrame)
        let mid = plan.camera(at: 5)
        XCTAssertEqual(mid.scale, 2, accuracy: 0.01)
        XCTAssertEqual(mid.centerX, 1000, accuracy: 1)
        XCTAssertEqual(plan.camera.sample(at: 0.5).scale, 1, accuracy: 1e-9)
        XCTAssertLessThan(plan.camera.sample(at: 9.9).scale, 1.02)

        // The same zoom following the cursor pans right.
        var follow = seg; follow.follow = true
        let p2 = makeProject(events: EventLog(mouse: m), duration: 10, edits: ProjectEdits(zooms: [follow]))
        // The target keeps the smoothed cursor inside the safe area (0.7 × half the viewport width).
        let plan2 = p2.plan(settings: fixedFrame)
        let cx = plan2.cursor.sample(at: 6.5).x
        XCTAssertGreaterThan(cx, 1700)
        XCTAssertEqual(plan2.target.sample(at: 6.5).centerX, cx - 0.7 * W / 4, accuracy: 1)
    }

    func testEmptyZoomListMeansNoZoom() {
        let ev = EventLog(mouse: mouse(700, 500, to: 6), clicks: [ClickEvent(t: 2, x: 700, y: 500)])
        let p = makeProject(events: ev, duration: 6, edits: ProjectEdits(zooms: []))
        let plan = p.plan(settings: RenderSettings())
        XCTAssertTrue(plan.camera.scale.allSatisfy { abs($0 - 1) < 1e-12 })
    }

    func testRetimedKeepsIdentityAndCenter() {
        let s = ZoomSegment.manual(id: "x", start: 1, end: 3, scale: 1.8, centerX: 10, centerY: 20, follow: true, settings: RenderSettings())
        let r = s.retimed(start: 2, end: 5, settings: RenderSettings())
        XCTAssertEqual(r.id, "x"); XCTAssertEqual(r.start, 2); XCTAssertEqual(r.end, 5)
        XCTAssertEqual(r.centerX, 10); XCTAssertEqual(r.scale, 1.8)
        XCTAssertEqual(r.firstEvent, 2 + RenderSettings().leadIn, accuracy: 1e-12)
    }

    func testTrimRangeClamps() {
        XCTAssertEqual(ProjectEdits().range(duration: 10).start, 0)
        XCTAssertEqual(ProjectEdits().range(duration: 10).end, 10)
        let r = ProjectEdits(trimStart: -3, trimEnd: 50).range(duration: 10)
        XCTAssertEqual(r.start, 0); XCTAssertEqual(r.end, 10)
        let inverted = ProjectEdits(trimStart: 6, trimEnd: 2).range(duration: 10, fps: 60)
        XCTAssertEqual(inverted.end - inverted.start, 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(Exporter.frameCount(duration: 9.5 - 1.25, fps: 60), 495)
    }

    func testEditsRoundTrip() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + ".glide")
        defer { try? FileManager.default.removeItem(at: dir) }
        try GlideProject.createDirectories(at: dir)
        var p = makeProject(events: EventLog(), duration: 5)
        p = GlideProject(url: dir, manifest: p.manifest, events: p.events)
        p.edits = ProjectEdits(trimStart: 0.5, trimEnd: 4,
                               zooms: [.manual(start: 1, end: 2, scale: 2, centerX: 3, centerY: 4, follow: false, settings: RenderSettings())])
        try p.save()
        try p.saveEdits()
        XCTAssertEqual(try GlideProject.load(from: dir).edits, p.edits)
        // Clearing edits removes the file.
        p.edits = ProjectEdits()
        try p.saveEdits()
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.editsURL.path))
    }
}
