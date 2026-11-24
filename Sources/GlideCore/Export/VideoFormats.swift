import AVFoundation
import CoreVideo
import VideoToolbox

/// Color handling (M1 simplification): every pixel buffer we encode or decode carries sRGB-encoded
/// BGRA values and is tagged BT.709 primaries/transfer/matrix. That way VideoToolbox only applies the
/// 709 Y'CbCr matrix in both directions and never re-maps the transfer curve, so raw → render → export
/// round-trips the captured pixel values.
public enum ColorTags {
    public static func apply709(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    public static var videoColorProperties: [String: Any] {
        [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }
}

public enum RawVideoFormat {
    /// Writer settings for the raw (no cursor) capture: HEVC at a high bitrate. Visually lossless
    /// matters because the renderer zooms into it.
    /// Constant quality, not a bitrate: screen capture is variable frame rate (a static terminal
    /// may send 1–2 frames/s), and a bitrate target spreads its budget over the *expected* frame
    /// rate, starving each real frame (1× text came out smeared at ~0.5 Mbit/s). Quality 0.85
    /// keeps text edges (~49 dB luma on 1× text vs ~36 dB before) for ~1.5× the size.
    public static func writerSettings(width: Int, height: Int, fps: Double = 60) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: ColorTags.videoColorProperties,
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: 0.85,
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
            ] as [String: Any],
        ]
    }

    public static func bgraBufferAttributes(width: Int, height: Int) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
    }
}
