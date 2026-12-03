import XCTest
@testable import GlideCore

final class PlannerTests: XCTestCase {
    let W = 2880.0, H = 1800.0

    func mouseHold(_ x: Double, _ y: Double, from t0: Double = 0, to t1: Double) -> [MouseEvent] {
        stride(from: t0, through: t1, by: 1.0 / 60).map { MouseEvent(t: $0, x: x, y: y) }
    }

    func clicks(_ list: [(Double, Double, Double)]) -> [ClickEvent] {
        list.flatMap { [ClickEvent(t: $0.0, x: $0.1, y: $0.2, phase: "down"),
                        ClickEvent(t: $0.0 + 0.08, x: $0.1, y: $0.2, phase: "up")] }
    }

    func plan(_ events: EventLog, duration: Double, settings: RenderSettings = RenderSettings()) -> CameraPlan {
        CameraPlanner.plan(events: events.sorted(), screenWidth: W, screenHeight: H, duration: duration, settings: settings)
    }

    // MARK: Segments

    func testSingleClickZoomsInAndOut() {
        let ev = EventLog(mouse: mouseHold(1000, 700, to: 8), clicks: clicks([(2.0, 1000, 700)]))
        let p = plan(ev, duration: 8)
        XCTAssertEqual(p.segments.count, 1)
        let seg = p.segments[0]
        XCTAssertEqual(seg.scale, 2.0, accuracy: 1e-9)
        XCTAssertEqual(seg.centerX, 1000, accuracy: 1e-9)
        XCTAssertEqual(seg.centerY, 700, accuracy: 1e-9)
        XCTAssertEqual(p.camera.sample(at: 0).scale, 1.0, accuracy: 1e-9)
        // Zoomed in shortly after the click…
        XCTAssertGreaterThan(p.camera.sample(at: 2.6).scale, 1.9)
        // …and back out at the end.
        XCTAssertLessThan(p.camera.sample(at: 7.9).scale, 1.02)
        // The zoom starts before the click (lead-in) but not much earlier.
        XCTAssertGreaterThan(p.camera.sample(at: 2.0).scale, 1.3)
        XCTAssertEqual(p.camera.sample(at: 1.6).scale, 1.0, accuracy: 1e-6)
    }

    func testNearbyClicksMerge() {
        let ev = EventLog(mouse: mouseHold(1000, 700, to: 8),
                          clicks: clicks([(2.0, 1000, 700), (2.8, 1150, 760), (3.6, 1100, 650)]))
        let p = plan(ev, duration: 8)
        XCTAssertEqual(p.segments.count, 1)
        XCTAssertEqual(p.segments[0].firstEvent, 2.0)
        XCTAssertEqual(p.segments[0].lastEvent, 3.6)
    }

    func testFarCornersSplit() {
        let ev = EventLog(mouse: mouseHold(200, 200, to: 10),
                          clicks: clicks([(2.0, 200, 200), (3.0, 2700, 1650)]))
        let p = plan(ev, duration: 10)
        XCTAssertEqual(p.segments.count, 2)
    }

    func testTimeGapSplits() {
        let ev = EventLog(mouse: mouseHold(1000, 700, to: 10), clicks: clicks([(2.0, 1000, 700), (5.0, 1010, 700)]))
        let p = plan(ev, duration: 10)
        XCTAssertEqual(p.segments.count, 2)
    }

    func testLongGapZoomsOutShortGapPans() {
        // Gap 2.0 s ≤ zoomOutGap → pans directly, stays zoomed.
        var ev = EventLog(mouse: mouseHold(400, 400, to: 10), clicks: clicks([(2.0, 400, 400), (4.0, 2500, 1500)]))
        var p = plan(ev, duration: 10)
        XCTAssertEqual(p.segments.count, 2)
        for t in stride(from: 2.4, through: 4.5, by: 0.05) {
            XCTAssertGreaterThan(p.camera.sample(at: t).scale, 1.8, "t=\(t)")
        }
        // Gap 5 s → zooms out in between.
        ev = EventLog(mouse: mouseHold(400, 400, to: 12), clicks: clicks([(2.0, 400, 400), (7.0, 2500, 1500)]))
        p = plan(ev, duration: 12)
        XCTAssertLessThan(p.camera.sample(at: 5.5).scale, 1.05)
    }

    func testScrollAndKeysAreActivity() {
        let ev = EventLog(mouse: mouseHold(800, 800, to: 8),
                          clicks: clicks([(1.0, 800, 800)]),
                          scrolls: [ScrollEvent(t: 4.0, x: 900, y: 820, dx: 0, dy: -5)],
                          keys: (0..<10).map { KeyEvent(t: 1.5 + Double($0) * 0.2, kind: "char") })
        let p = plan(ev, duration: 8)
        XCTAssertEqual(p.segments.count, 1)
        XCTAssertEqual(p.segments[0].lastEvent, 4.0)
    }

    func testFocusRectIsUsed() {
        let ev = EventLog(mouse: mouseHold(1000, 700, to: 6), clicks: clicks([(2.0, 1000, 700)]),
                          focusRects: [FocusRect(t: 2.0, x: 900, y: 650, w: 600, h: 100)])
        let p = plan(ev, duration: 6)
        XCTAssertEqual(p.segments[0].centerX, 1200, accuracy: 1e-9)
        XCTAssertEqual(p.segments[0].centerY, 700, accuracy: 1e-9)
    }

    // MARK: Bounds & determinism

    func testViewportNeverLeavesScreen() {
        // Clicks hugging every corner and edge, plus a fast mouse sweep.
        var mouse: [MouseEvent] = []
        for i in 0...1200 {
            let t = Double(i) / 120
            mouse.append(MouseEvent(t: t, x: W / 2 + sin(t * 3) * W * 0.55, y: H / 2 + cos(t * 2.3) * H * 0.55))
        }
        let ev = EventLog(mouse: mouse, clicks: clicks([(1.0, 0, 0), (2.0, W, 0), (3.5, W, H), (4.2, 0, H), (6.0, 5, 900)]))
        var settings = RenderSettings()
        settings.maxZoom = 3
        let p = plan(ev, duration: 10, settings: settings)
        for i in 0..<p.camera.count {
            let s = p.camera.scale[i]
            XCTAssertGreaterThanOrEqual(s, 1.0 - 1e-12)
            let hw = W / (2 * s), hh = H / (2 * s)
            XCTAssertGreaterThanOrEqual(p.camera.cx[i] - hw, -1e-6)
            XCTAssertLessThanOrEqual(p.camera.cx[i] + hw, W + 1e-6)
            XCTAssertGreaterThanOrEqual(p.camera.cy[i] - hh, -1e-6)
            XCTAssertLessThanOrEqual(p.camera.cy[i] + hh, H + 1e-6)
        }
    }

    /// Zooming into a corner moves both axes together: the viewport stays pinned to the corner
    /// the whole way in and out, rather than one axis reaching it before the other.
    func testCornerZoomMovesBothAxesTogether() {
        let ev = EventLog(mouse: mouseHold(30, H - 30, to: 8), clicks: clicks([(2.0, 30, H - 30)]))
        let p = plan(ev, duration: 8)
        XCTAssertEqual(p.segments.count, 1)
        var t = 0.0
        while t < 8 {
            let c = p.camera(at: t)
            XCTAssertEqual(c.centerX - W / (2 * c.scale), 0, accuracy: 0.5, "left edge at t=\(t)")
            XCTAssertEqual(c.centerY + H / (2 * c.scale), H, accuracy: 0.5, "bottom edge at t=\(t)")
            t += 1.0 / 60
        }
        XCTAssertGreaterThan(p.camera(at: 3).scale, 1.5)
    }

    func testDeterministic() {
        let ev = EventLog(mouse: mouseHold(500, 500, to: 6) + mouseHold(2000, 1200, from: 6.01, to: 12),
                          clicks: clicks([(2.0, 500, 500), (7.0, 2000, 1200)]),
                          keys: [KeyEvent(t: 2.5, kind: "char")])
        let a = plan(ev, duration: 12), b = plan(ev, duration: 12)
        XCTAssertEqual(a.camera, b.camera)
        XCTAssertEqual(a.cursor, b.cursor)
        XCTAssertEqual(a.segments, b.segments)
    }

    func testFollowKeepsCursorInView() {
        // Click, then the cursor wanders to the right while staying active (scrolling).
        var mouse = mouseHold(800, 900, to: 2)
        for i in 0...240 { mouse.append(MouseEvent(t: 2 + Double(i) / 120, x: 800 + Double(i) * 4, y: 900)) }
        let scrolls = (0..<20).map { ScrollEvent(t: 2.0 + Double($0) * 0.1, x: 800 + Double($0) * 48, y: 900, dx: 0, dy: -3) }
        let ev = EventLog(mouse: mouse, clicks: clicks([(1.5, 800, 900)]), scrolls: scrolls)
        var settings = RenderSettings()
        settings.minZoom = 1.0 // keep it one segment regardless of spread
        let p = plan(ev, duration: 6, settings: settings)
        let t = 3.5
        let cam = p.target.sample(at: t)
        let c = p.cursor.sample(at: t)
        let hw = W / (2 * cam.scale)
        XCTAssertLessThanOrEqual(abs(c.x - cam.centerX), hw * settings.safeArea + 1)
    }

    // MARK: Cursor smoothing

    func testClickLandsExactly() {
        // Fast move straight into a click.
        var mouse: [MouseEvent] = []
        for i in 0...120 { let t = Double(i) / 120; mouse.append(MouseEvent(t: t, x: 100 + 1500 * t, y: 100 + 800 * t)) }
        let ev = EventLog(mouse: mouse, clicks: clicks([(1.0, 1600, 900)]))
        let track = CursorSmoother.smooth(events: ev.sorted(), duration: 2, settings: RenderSettings())
        let at = track.sample(at: 1.0)
        XCTAssertEqual(at.x, 1600, accuracy: 0.5)
        XCTAssertEqual(at.y, 900, accuracy: 0.5)
        // Smoothing actually smooths: mid-move the cursor lags the raw path.
        let mid = track.sample(at: 0.5)
        XCTAssertLessThan(mid.x, 850)
    }

    func testSpringConverges() {
        var s = CriticalSpring(x: 0)
        for _ in 0..<240 { s.step(target: 100, omega: 28, dt: 1.0 / 240) }
        XCTAssertEqual(s.x, 100, accuracy: 0.01)
        // Critically damped from rest never overshoots.
        var s2 = CriticalSpring(x: 0)
        for _ in 0..<2400 { s2.step(target: 1, omega: 7, dt: 1.0 / 240); XCTAssertLessThanOrEqual(s2.x, 1 + 1e-12) }
    }
}
