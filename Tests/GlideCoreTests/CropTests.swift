import XCTest
@testable import GlideCore

final class CropTests: XCTestCase {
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

    func testValidCrop() {
        XCTAssertNil(GlideProject.validCrop(nil, videoWidth: W, videoHeight: H))
        XCTAssertNil(GlideProject.validCrop(PixelRect(minX: 0, minY: 0, maxX: W, maxY: H), videoWidth: W, videoHeight: H),
                     "the whole video is no crop")
        XCTAssertNil(GlideProject.validCrop(PixelRect(minX: 10, minY: 10, maxX: 20, maxY: 500), videoWidth: W, videoHeight: H),
                     "too narrow")
        let c = GlideProject.validCrop(PixelRect(minX: -50, minY: 100.4, maxX: 1000, maxY: 9999), videoWidth: W, videoHeight: H)
        XCTAssertEqual(c, PixelRect(minX: 0, minY: 100, maxX: 1000, maxY: H))
    }

    func testOldEditsDecodeWithoutCrop() throws {
        let e = try JSONDecoder().decode(ProjectEdits.self, from: Data(#"{"version":1,"trimStart":0}"#.utf8))
        XCTAssertNil(e.crop)
    }

    func testCameraStaysInsideCrop() {
        // Activity near the right edge of the crop; the zoomed viewport must not leave the crop.
        let crop = PixelRect(minX: 400, minY: 200, maxX: 1600, maxY: 1000)
        let ev = EventLog(mouse: mouse(1550, 950, to: 10), clicks: [ClickEvent(t: 4, x: 1550, y: 950)])
        let p = makeProject(events: ev, duration: 10, edits: ProjectEdits(crop: crop))
        let plan = p.plan(settings: RenderSettings())
        XCTAssertEqual(plan.cropWidth, 1200); XCTAssertEqual(plan.cropHeight, 800)
        var zoomed = false
        for t in stride(from: 0.0, through: 10, by: 0.05) {
            let c = plan.camera(at: t)
            let hw = 1200 / c.scale / 2, hh = 800 / c.scale / 2
            XCTAssertGreaterThanOrEqual(c.centerX - hw, crop.minX - 0.5, "t=\(t)")
            XCTAssertLessThanOrEqual(c.centerX + hw, crop.maxX + 0.5, "t=\(t)")
            XCTAssertGreaterThanOrEqual(c.centerY - hh, crop.minY - 0.5, "t=\(t)")
            XCTAssertLessThanOrEqual(c.centerY + hh, crop.maxY + 0.5, "t=\(t)")
            if c.scale > 1.2 { zoomed = true }
        }
        XCTAssertTrue(zoomed)
        // The cursor is reported in video pixels.
        let cur = plan.cursor(at: 8)
        XCTAssertEqual(cur.x, 1550, accuracy: 1); XCTAssertEqual(cur.y, 950, accuracy: 1)
    }

    func testActivityOutsideCropMakesNoZoom() {
        let crop = PixelRect(minX: 0, minY: 0, maxX: 1000, maxY: 800)
        let ev = EventLog(mouse: mouse(2500, 1500, to: 10), clicks: [ClickEvent(t: 4, x: 2500, y: 1500)])
        let p = makeProject(events: ev, duration: 10, edits: ProjectEdits(crop: crop))
        XCTAssertTrue(p.effectiveZooms(settings: RenderSettings()).isEmpty)
        // The zooms keep video-pixel centres.
        let inside = makeProject(events: EventLog(mouse: mouse(700, 500, to: 10), clicks: [ClickEvent(t: 4, x: 700, y: 500)]),
                                 duration: 10, edits: ProjectEdits(crop: PixelRect(minX: 300, minY: 100, maxX: 1500, maxY: 900)))
        let z = inside.effectiveZooms(settings: RenderSettings())
        XCTAssertEqual(z.count, 1)
        XCTAssertTrue((300...1500).contains(z[0].centerX) && (100...900).contains(z[0].centerY))
    }
}
