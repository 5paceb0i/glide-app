import XCTest
@testable import GlideCore

final class EventLogTests: XCTestCase {
    func testBuildLogUsesFrameOriginAndSourcePixels() {
        let rec = EventRecorder(collectFocusRects: false)
        let origin = 1000.0
        // Secondary Retina display left of the main one.
        let mapper = CoordinateMapper(displayFrame: CGRect(x: -1512, y: 0, width: 1512, height: 982), scale: 2)
        rec.append(.init(host: 999.0, kind: .move, location: CGPoint(x: -1500, y: 10)))   // before first frame
        rec.append(.init(host: 999.5, kind: .move, location: CGPoint(x: -1400, y: 20)))   // latest before first frame
        rec.append(.init(host: 1000.25, kind: .down("left"), location: CGPoint(x: -756, y: 491)))
        rec.append(.init(host: 1000.30, kind: .up("left"), location: CGPoint(x: -756, y: 491)))
        rec.append(.init(host: 1000.5, kind: .key("char", label: nil), location: .zero))
        rec.append(.init(host: 1000.6, kind: .scroll(dx: 0, dy: -4), location: CGPoint(x: -1512, y: 0)))
        rec.append(.init(host: 1009.0, kind: .move, location: .zero))                       // after stop
        let log = rec.buildLog(origin: origin, duration: 5, mapper: mapper)

        XCTAssertEqual(log.mouse.first, MouseEvent(t: 0, x: 224, y: 40))
        XCTAssertEqual(log.clicks.count, 2)
        XCTAssertEqual(log.clicks[0].t, 0.25, accuracy: 1e-9)
        XCTAssertEqual(log.clicks[0].x, 1512); XCTAssertEqual(log.clicks[0].y, 982)
        XCTAssertEqual(log.keys, [KeyEvent(t: 0.5, kind: "char")].map { KeyEvent(t: $0.t, kind: $0.kind) })
        XCTAssertEqual(log.scrolls.first?.x, 0); XCTAssertEqual(log.scrolls.first?.y, 0)
        XCTAssertTrue(log.mouse.allSatisfy { $0.t >= 0 && $0.t <= 5 })
    }

    func testOffDisplayAndSyntheticEventsAreDropped() {
        let rec = EventRecorder(collectFocusRects: false)
        let mapper = CoordinateMapper(displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
        rec.append(.init(host: 1.0, kind: .down("left"), location: CGPoint(x: 1007, y: 18)))
        rec.append(.init(host: 1.05, kind: .down("left"), location: CGPoint(x: 20000, y: 20000))) // menu-tracking fake
        rec.append(.init(host: 1.1, kind: .up("left"), location: CGPoint(x: -4197, y: 18)))       // other display
        rec.append(.init(host: 1.2, kind: .key("char", label: nil), location: CGPoint(x: 20000, y: 20000)))  // keys keep
        let log = rec.buildLog(origin: 0, duration: 5, mapper: mapper)
        XCTAssertEqual(log.clicks.map(\.x), [2014])
        XCTAssertEqual(log.keys.count, 1)
    }

    func testClicksOnOwnWindowsAreDropped() {
        let rec = EventRecorder(collectFocusRects: false)
        let mapper = CoordinateMapper(displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
        rec.append(.init(host: 1.0, kind: .down("left"), location: CGPoint(x: 100, y: 100)))
        rec.append(.init(host: 1.1, kind: .up("left"), location: CGPoint(x: 100, y: 100)))
        rec.append(.init(host: 2.0, kind: .down("left"), location: CGPoint(x: 1007, y: 12))) // Glide menu bar item
        rec.append(.init(host: 2.1, kind: .up("left"), location: CGPoint(x: 1007, y: 12)))
        rec.markOwnClick(host: 2.0)
        let log = rec.buildLog(origin: 0, duration: 5, mapper: mapper)
        XCTAssertEqual(log.clicks.map(\.t), [1.0, 1.1])
        XCTAssertEqual(log.mouse.last?.x, 2014) // the cursor still moves there
    }
}
