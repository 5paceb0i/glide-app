import XCTest
@testable import GlideCore

final class SpeedTests: XCTestCase {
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

    func testOldEditsDecodeAsNormalSpeed() throws {
        let json = #"{"version":1,"trimStart":0}"#
        let e = try JSONDecoder().decode(ProjectEdits.self, from: Data(json.utf8))
        XCTAssertEqual(e.playbackSpeed, 1)
        XCTAssertEqual(ProjectEdits(speed: 9).playbackSpeed, ProjectEdits.speedRange.upperBound)
    }

    func testOutputDurationAndFrameTimes() {
        let e = ProjectEdits(trimStart: 1, trimEnd: 9, speed: 2)
        XCTAssertEqual(e.outputDuration(duration: 10), 4, accuracy: 1e-9)
        XCTAssertEqual(Exporter.frameCount(duration: e.outputDuration(duration: 10), fps: 60), 240)
    }

    func testAutoZoomsAreTimedInOutputSeconds() {
        // One click at 4 s. At 2× the lead-in and hold are output seconds = twice as long in recording time.
        let ev = EventLog(mouse: mouse(700, 500, to: 12), clicks: [ClickEvent(t: 4, x: 700, y: 500)])
        let s = RenderSettings()
        let normal = makeProject(events: ev, duration: 12).effectiveZooms(settings: s)
        let fast = makeProject(events: ev, duration: 12, edits: ProjectEdits(speed: 2)).effectiveZooms(settings: s)
        XCTAssertEqual(normal.count, 1); XCTAssertEqual(fast.count, 1)
        XCTAssertEqual(normal[0].start, 4 - s.leadIn, accuracy: 1e-9)
        XCTAssertEqual(normal[0].end, 4 + s.holdAfter, accuracy: 1e-9)
        XCTAssertEqual(fast[0].firstEvent, 4, accuracy: 1e-9) // still on the click
        XCTAssertEqual(fast[0].start, 4 - 2 * s.leadIn, accuracy: 1e-9)
        XCTAssertEqual(fast[0].end, 4 + 2 * s.holdAfter, accuracy: 1e-9)
    }

    func testCameraAtSpeedMatchesTheSameRecordingMoment() {
        // The camera at recording time t (speed k) equals the 1× camera of a recording k× faster, at t / k.
        let ev = EventLog(mouse: mouse(700, 500, to: 12),
                          clicks: [ClickEvent(t: 3, x: 700, y: 500), ClickEvent(t: 8, x: 2400, y: 1500)])
        let s = RenderSettings()
        let fast = makeProject(events: ev, duration: 12, edits: ProjectEdits(speed: 2)).plan(settings: s)
        let ref = makeProject(events: ev.timeScaled(by: 0.5), duration: 6).plan(settings: s)
        for t in stride(from: 0.0, through: 12, by: 0.37) {
            let a = fast.camera(at: t), b = ref.camera.sample(at: t / 2)
            XCTAssertEqual(a.scale, b.scale, accuracy: 1e-9)
            XCTAssertEqual(a.centerX, b.centerX, accuracy: 1e-6)
        }
        // Zoomed in on the click (recording time), and segments are reported in recording time.
        XCTAssertGreaterThan(fast.camera(at: 3.3).scale, 1.5)
        XCTAssertEqual(fast.segments.first?.firstEvent ?? -1, 3, accuracy: 1e-9)
    }

    func testManualZoomsStayOnTheirRecordingTimes() {
        let seg = ZoomSegment.manual(start: 4, end: 8, scale: 2, centerX: 1000, centerY: 900, follow: false, settings: RenderSettings())
        for speed in [1.0, 1.5, 3.0] {
            let p = makeProject(events: EventLog(mouse: mouse(700, 500, to: 12)), duration: 12,
                                edits: ProjectEdits(zooms: [seg], speed: speed)).plan(settings: RenderSettings())
            XCTAssertEqual(p.camera(at: 2).scale, 1, accuracy: 1e-6, "speed \(speed)")
            XCTAssertEqual(p.camera(at: 7.5).scale, 2, accuracy: 0.02, "speed \(speed)")
            XCTAssertEqual(p.segments.first?.start ?? -1, 4, accuracy: 1e-9)
        }
    }
}

final class MediaModelTests: XCTestCase {
    func testOldManifestHasNoMedia() throws {
        let json = #"{"version":1,"displayID":1,"displayX":0,"displayY":0,"displayWidth":1440,"displayHeight":900,"scaleFactor":2,"videoWidth":2880,"videoHeight":1800,"fps":60,"startHostTime":0,"duration":10,"colorSpace":"sRGB"}"#
        let m = try JSONDecoder().decode(Manifest.self, from: Data(json.utf8))
        XCTAssertTrue(m.audioTracks.isEmpty)
        XCTAssertNil(m.webcam)
    }

    func testVolumes() {
        var e = ProjectEdits()
        XCTAssertEqual(e.volume("mic"), 1)
        e.setVolume(0.4, for: "mic")
        XCTAssertEqual(e.volume("mic"), 0.4)
        e.setVolume(1, for: "mic")
        XCTAssertNil(e.volumes)
        XCTAssertTrue(e.isEmpty)
    }

    func testOldSettingsGetWebcamDefaults() throws {
        let s = try RenderSettings.decode(from: Data(#"{"maxZoom": 2.5}"#.utf8))
        XCTAssertEqual(s.maxZoom, 2.5)
        XCTAssertEqual(s.webcamShape, "circle")
        XCTAssertTrue(s.showWebcam)
    }
}
