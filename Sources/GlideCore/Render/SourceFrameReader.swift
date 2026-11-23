import AVFoundation
import CoreVideo

/// Sequentially decodes the variable-frame-rate raw capture and answers "latest frame with PTS ≤ t".
/// Times are seconds relative to the first frame. Requests must be non-decreasing.
final class SourceFrameReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var firstPTS: Double?
    private var current: (t: Double, pb: CVPixelBuffer)?
    private var pending: (t: Double, pb: CVPixelBuffer)?
    private var started = false
    let width: Int
    let height: Int

    init(url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw GlideError.message("No video track in \(url.lastPathComponent)")
        }
        let size = try await track.load(.naturalSize)
        width = Int(size.width); height = Int(size.height)
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? GlideError.message("Cannot read \(url.lastPathComponent)") }
    }

    private func readNext() -> (t: Double, pb: CVPixelBuffer)? {
        while let sb = output.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            if firstPTS == nil { firstPTS = pts }
            return (pts - firstPTS!, pb)
        }
        if reader.status == .failed { NSLog("Glide: source read failed: \(String(describing: reader.error))") }
        return nil
    }

    /// Returns the frame to show at `t` and whether it differs from the previous call's frame.
    func frame(at t: Double) -> (pb: CVPixelBuffer, changed: Bool)? {
        var changed = false
        if !started {
            started = true
            current = readNext()
            pending = readNext()
            changed = current != nil
        }
        while let p = pending, p.t <= t + 1e-6 {
            current = p
            pending = readNext()
            changed = true
        }
        guard let c = current else { return nil }
        return (c.pb, changed)
    }
}
