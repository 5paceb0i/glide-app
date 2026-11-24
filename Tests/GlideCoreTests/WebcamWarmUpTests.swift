import CoreVideo
import XCTest
@testable import GlideCore

final class WebcamWarmUpTests: XCTestCase {
    private func buffer(luma: UInt8) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let base = CVPixelBufferGetBaseAddressOfPlane(pb!, 0)!
        memset(base, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(pb!, 0) * CVPixelBufferGetHeightOfPlane(pb!, 0))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }

    func testBlackWarmUpFrameIsDetected() {
        // Measured on a FaceTime HD camera: warm-up frames average ~18, the first real frame ~127.
        XCTAssertLessThan(WebcamRecorder.meanLuma(buffer(luma: 18)), 24)
        XCTAssertGreaterThan(WebcamRecorder.meanLuma(buffer(luma: 40)), 24) // a dim room still counts
        XCTAssertEqual(WebcamRecorder.meanLuma(buffer(luma: 127)), 127, accuracy: 0.5)
    }
}
