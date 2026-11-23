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
}
