import XCTest
@testable import GlideCore

final class WindowCaptureTests: XCTestCase {
    // A 800×500 pt window at (300, 200) on a 2× display → 1600×1000 px video.
    let start = CGRect(x: 300, y: 200, width: 800, height: 500)

    func testMapperAtStartIsWindowOriginTimesScale() {
        let m = MovingWindowMapper.mapper(windowFrame: start, videoWidth: 1600, videoHeight: 1000)
        let p = m.toSource(CGPoint(x: 300, y: 200))
        XCTAssertEqual(p.x, 0, accuracy: 1e-9); XCTAssertEqual(p.y, 0, accuracy: 1e-9)
        let q = m.toSource(CGPoint(x: 700, y: 450))
        XCTAssertEqual(q.x, 800, accuracy: 1e-9); XCTAssertEqual(q.y, 500, accuracy: 1e-9)
    }

    func testMovedWindowFollowsItsFrame() {
        let mover = MovingWindowMapper(frames: [(10, start), (12, start.offsetBy(dx: -250, dy: 100))],
                                       videoWidth: 1600, videoHeight: 1000)
        // Window centre before and after the move maps to the video centre.
        let a = mover.mapper(at: 11).toSource(CGPoint(x: 700, y: 450))
        let b = mover.mapper(at: 13).toSource(CGPoint(x: 450, y: 550))
        XCTAssertEqual(a.x, 800, accuracy: 1e-9); XCTAssertEqual(a.y, 500, accuracy: 1e-9)
        XCTAssertEqual(b.x, 800, accuracy: 1e-9); XCTAssertEqual(b.y, 500, accuracy: 1e-9)
        // Before the first sample, the first frame applies.
        let c = mover.mapper(at: 0).toSource(CGPoint(x: 300, y: 200))
        XCTAssertEqual(c.x, 0, accuracy: 1e-9)
    }

    func testResizedWindowIsFitCentered() {
        // Twice as wide, same height: scaled by 0.5 → 1 px/pt, letterboxed top and bottom by 250 px.
        let m = MovingWindowMapper.mapper(windowFrame: CGRect(x: 300, y: 200, width: 1600, height: 500),
                                          videoWidth: 1600, videoHeight: 1000)
        XCTAssertEqual(m.scale, 1, accuracy: 1e-9)
        let p = m.toSource(CGPoint(x: 300, y: 200))
        XCTAssertEqual(p.x, 0, accuracy: 1e-9); XCTAssertEqual(p.y, 250, accuracy: 1e-9)
        let q = m.toSource(CGPoint(x: 1900, y: 700))
        XCTAssertEqual(q.x, 1600, accuracy: 1e-9); XCTAssertEqual(q.y, 750, accuracy: 1e-9)
    }

    func testOddSizedWindowIsCapturedOneToOne() {
        // 1221×595 pt window on a 1× display → 1220×594 video (even). Must stay exactly 1 px/pt,
        // top-left aligned (trimming the last column/row), never resampled by 1220/1221.
        let r = CGRect(x: 92, y: -1030, width: 1221, height: 595)
        let m = MovingWindowMapper.mapper(windowFrame: r, videoWidth: 1220, videoHeight: 594, nativeScale: 1)
        XCTAssertEqual(m.scale, 1)
        XCTAssertEqual(m.displayFrame, CGRect(x: 92, y: -1030, width: 1220, height: 594))
        // Retina: half-point origins snap to the pixel grid.
        let r2 = CGRect(x: 10.5, y: 20, width: 800, height: 500)
        let m2 = MovingWindowMapper.mapper(windowFrame: r2, videoWidth: 1600, videoHeight: 1000, nativeScale: 2)
        XCTAssertEqual(m2.scale, 2)
        XCTAssertEqual(m2.displayFrame.minX, 10.5)
        // Resized a lot: falls back to fit.
        let m3 = MovingWindowMapper.mapper(windowFrame: CGRect(x: 0, y: 0, width: 1600, height: 500),
                                           videoWidth: 1600, videoHeight: 1000, nativeScale: 2)
        XCTAssertEqual(m3.scale, 1, accuracy: 1e-9)
    }

    func testWindowLogDropsOutsideClicksButKeepsNearbyMoves() {
        let rec = EventRecorder(collectFocusRects: false)
        let mover = MovingWindowMapper(frames: [(0, start), (2, start.offsetBy(dx: 100, dy: 0))],
                                       videoWidth: 1600, videoHeight: 1000)
        let base = MovingWindowMapper.mapper(windowFrame: start, videoWidth: 1600, videoHeight: 1000)
        rec.append(.init(host: 1.0, kind: .down("left"), location: CGPoint(x: 310, y: 210)))  // inside
        rec.append(.init(host: 1.1, kind: .down("left"), location: CGPoint(x: 1200, y: 210))) // another app
        rec.append(.init(host: 1.2, kind: .move, location: CGPoint(x: 1200, y: 210)))         // just outside: kept
        rec.append(.init(host: 1.3, kind: .move, location: CGPoint(x: 5000, y: 210)))         // far away: dropped
        rec.append(.init(host: 3.0, kind: .down("left"), location: CGPoint(x: 410, y: 210)))  // inside after the move
        rec.append(.init(host: 3.1, kind: .scroll(dx: 0, dy: 3), location: CGPoint(x: 250, y: 210))) // left of moved window
        let log = rec.buildLog(origin: 0, duration: 5, mapper: base, window: mover)
        XCTAssertEqual(log.clicks.map(\.x), [20, 20])
        XCTAssertEqual(log.clicks.map(\.t), [1.0, 3.0])
        XCTAssertTrue(log.mouse.contains { $0.t == 1.2 && $0.x == 1800 })
        XCTAssertFalse(log.mouse.contains { $0.t == 1.3 })
        XCTAssertTrue(log.scrolls.isEmpty)
    }

    func testManifestSourceRoundTrips() throws {
        var m = Manifest(displayID: 1, displayX: 300, displayY: 200, displayWidth: 800, displayHeight: 500, scaleFactor: 2,
                         videoWidth: 1600, videoHeight: 1000, startHostTime: 0, duration: 3)
        m.source = CaptureSourceInfo(kind: "window", name: "Doc", appName: "TextEdit", bundleID: "com.apple.TextEdit", cornerRadius: 22)
        let back = try JSONDecoder().decode(Manifest.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
        XCTAssertEqual(back.source?.cornerRadius, 22)
    }

    func testRecordingOptionsTargetRoundTrips() throws {
        var o = RecordingOptions()
        o.target = .window(42)
        XCTAssertEqual(try JSONDecoder().decode(RecordingOptions.self, from: JSONEncoder().encode(o)).target, .window(42))
        // Options saved before targets existed still decode.
        let old = #"{"systemAudio":true,"microphone":false,"camera":false}"#
        XCTAssertNil(try JSONDecoder().decode(RecordingOptions.self, from: Data(old.utf8)).target)
    }
}

final class ProjectNameTests: XCTestCase {
    private let date = DateComponents(calendar: .current, year: 2026, month: 11, day: 28, hour: 15, minute: 32).date!

    func testNamedAfterSourceAndTime() {
        XCTAssertEqual(RecordingSession.projectName(source: "Pull requests · GitHub", date: date), "Pull requests · GitHub — 2026-11-28 15.32")
        XCTAssertEqual(RecordingSession.projectName(source: "Built-in Retina Display", date: date), "Built-in Retina Display — 2026-11-28 15.32")
        XCTAssertEqual(RecordingSession.projectName(source: nil, date: date), "Recording — 2026-11-28 15.32")
        XCTAssertEqual(RecordingSession.projectName(source: "  ", date: date), "Recording — 2026-11-28 15.32")
    }

    func testUnsafeCharactersAndLongTitles() {
        XCTAssertEqual(RecordingSession.projectName(source: "a/b: c\nd", date: date), "a-b- c d — 2026-11-28 15.32")
        XCTAssertEqual(RecordingSession.projectName(source: ".hidden", date: date), "hidden — 2026-11-28 15.32")
        let long = RecordingSession.projectName(source: "Google Chrome — github.com — " + String(repeating: "x", count: 100), date: date)
        XCTAssertEqual(long, "Google Chrome — github.com — " + String(repeating: "x", count: 20) + "… — 2026-11-28 15.32")
    }

    func testRename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let a = dir.appendingPathComponent("a.glide"), b = dir.appendingPathComponent("Other.glide")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let renamed = try GlideProject.rename(at: a, to: "  My demo: take 2  ")
        XCTAssertEqual(renamed.lastPathComponent, "My demo- take 2.glide")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertThrowsError(try GlideProject.rename(at: renamed, to: "Other"))
        XCTAssertThrowsError(try GlideProject.rename(at: renamed, to: "   "))
        // Changing only the capitalisation is allowed.
        let recased = try GlideProject.rename(at: renamed, to: "my demo- take 2")
        XCTAssertEqual(recased.lastPathComponent, "my demo- take 2.glide")
    }
}

final class WebPageTests: XCTestCase {
    func testDisplayHost() {
        XCTAssertEqual(WebPage.displayHost(URL(string: "https://www.github.com/a/b?c=1")!), "github.com")
        XCTAssertEqual(WebPage.displayHost(URL(string: "http://Docs.Example.org")!), "docs.example.org")
        XCTAssertNil(WebPage.displayHost(URL(string: "file:///Users/me/a.txt")!))
        XCTAssertNil(WebPage.displayHost(URL(string: "about:blank")!))
    }
}
