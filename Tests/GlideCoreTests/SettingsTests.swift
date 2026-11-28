import XCTest
@testable import GlideCore

final class SettingsTests: XCTestCase {
    func testPartialJSONKeepsDefaults() throws {
        let s = try RenderSettings.decode(from: Data(#"{"maxZoom": 3.0, "codec": "hevc"}"#.utf8))
        XCTAssertEqual(s.maxZoom, 3.0)
        XCTAssertEqual(s.codec, "hevc")
        XCTAssertEqual(s.minZoom, RenderSettings().minZoom)
        XCTAssertEqual(s.blurSamples, RenderSettings().blurSamples)
    }

    func testCanvasShapeKeepsResolutionTier() {
        var s = RenderSettings()
        XCTAssertEqual(s.canvasAspect?.id, "16:9")
        s.setResolution(shortSide: 1440)
        XCTAssertEqual([s.outputWidth, s.outputHeight], [2560, 1440])
        s.setCanvas(RenderSettings.canvasAspects.first { $0.id == "9:16" }!)
        XCTAssertEqual([s.outputWidth, s.outputHeight], [1440, 2560])
        s.setCanvas(RenderSettings.canvasAspects.first { $0.id == "4:5" }!)
        XCTAssertEqual([s.outputWidth, s.outputHeight], [1440, 1800])
        s.setResolution(shortSide: 2160)
        XCTAssertEqual([s.outputWidth, s.outputHeight], [2160, 2700])
        XCTAssertEqual(s.canvasAspect?.id, "4:5")
        s.setCanvas(RenderSettings.canvasAspects.first { $0.id == "4:3" }!)
        XCTAssertEqual([s.outputWidth, s.outputHeight], [2880, 2160])
    }

    func testOutputSizesAreEven() {
        for a in RenderSettings.canvasAspects {
            for t in RenderSettings.resolutionTiers {
                let o = RenderSettings.outputSize(aspect: a, shortSide: t.shortSide)
                XCTAssertEqual(o.width % 2, 0); XCTAssertEqual(o.height % 2, 0)
                XCTAssertEqual(min(o.width, o.height), t.shortSide)
            }
        }
    }
}
