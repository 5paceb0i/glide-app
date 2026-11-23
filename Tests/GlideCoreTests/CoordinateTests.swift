import XCTest
@testable import GlideCore

final class CoordinateTests: XCTestCase {
    func testMainRetinaDisplay() {
        let m = CoordinateMapper(displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
        let p = m.toSource(CGPoint(x: 100, y: 50.25))
        XCTAssertEqual(p.x, 200); XCTAssertEqual(p.y, 100.5)
        let br = m.toSource(CGPoint(x: 1512, y: 982))
        XCTAssertEqual(br.x, 3024); XCTAssertEqual(br.y, 1964)
    }

    func testSecondaryDisplayNegativeOrigin() {
        // A 1x display to the left of and above the main display.
        let m = CoordinateMapper(displayFrame: CGRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 1)
        let p = m.toSource(CGPoint(x: -1900, y: -100))
        XCTAssertEqual(p.x, 20); XCTAssertEqual(p.y, 100)
        // A Retina display with a negative origin.
        let r = CoordinateMapper(displayFrame: CGRect(x: -1728, y: -1117, width: 1728, height: 1117), scale: 2)
        let q = r.toSource(CGPoint(x: -1728, y: -1117))
        XCTAssertEqual(q.x, 0); XCTAssertEqual(q.y, 0)
        let c = r.toSource(CGPoint(x: -864, y: -558.5))
        XCTAssertEqual(c.x, 1728); XCTAssertEqual(c.y, 1117)
    }

    func testRoundTripAndRects() {
        let m = CoordinateMapper(displayFrame: CGRect(x: 1512, y: -300, width: 2560, height: 1440), scale: 2)
        let src = m.toSource(CGPoint(x: 2000.5, y: 10))
        let back = m.toGlobal(x: src.x, y: src.y)
        XCTAssertEqual(back.x, 2000.5, accuracy: 1e-9); XCTAssertEqual(back.y, 10, accuracy: 1e-9)
        let r = m.toSource(rect: CGRect(x: 1612, y: -200, width: 50, height: 20))
        XCTAssertEqual(r.x, 200); XCTAssertEqual(r.y, 200); XCTAssertEqual(r.w, 100); XCTAssertEqual(r.h, 40)
    }

    func testTrackSamplingInterpolates() {
        let t = CameraTrack(rate: 240, cx: [0, 240], cy: [0, 0], scale: [1, 4])
        let s = t.sample(at: 0.5 / 240)
        XCTAssertEqual(s.centerX, 120, accuracy: 1e-9)
        XCTAssertEqual(s.scale, 2, accuracy: 1e-9) // log-space midpoint of 1 and 4
        XCTAssertEqual(t.sample(at: 99).centerX, 240) // clamps past the end
    }
}
