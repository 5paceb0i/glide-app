import AVFoundation
import CoreVideo

/// Supplies raw screen frames by time (seconds on the movie timeline; 0 = first captured frame).
public protocol FrameSource: AnyObject {
    /// The frame to show at `t` (latest frame with PTS ≤ t) and whether it differs from the frame
    /// returned by the previous call.
    func frame(at t: Double) -> (pb: CVPixelBuffer, changed: Bool)?
}

/// Sequential decoder for export. Requests must be non-decreasing in time.
final class SourceFrameReader: FrameSource {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var current: (t: Double, pb: CVPixelBuffer)?
    private var pending: (t: Double, pb: CVPixelBuffer)?
    private var started = false

    /// `startTime`: first time that will be requested. Decoding begins at the preceding keyframe,
    /// so the frame on screen at `startTime` is always available.
    init(url: URL, startTime: Double = 0) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw GlideError.message("No video track in \(url.lastPathComponent)")
        }
        reader = try AVAssetReader(asset: asset)
        if startTime > 0 {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: startTime, preferredTimescale: 600), duration: .positiveInfinity)
        }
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
            return (CMSampleBufferGetPresentationTimeStamp(sb).seconds, pb)
        }
        if reader.status == .failed { NSLog("Glide: source read failed: \(String(describing: reader.error))") }
        return nil
    }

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
