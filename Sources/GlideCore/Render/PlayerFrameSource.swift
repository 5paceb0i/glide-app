import AVFoundation
import CoreVideo

/// Random-access frame source for the live preview: an AVPlayer (the playback clock and seeking)
/// with an AVPlayerItemVideoOutput delivering decoded BGRA frames.
public final class PlayerFrameSource: FrameSource {
    public let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var last: CVPixelBuffer?

    public convenience init(url: URL) {
        self.init(item: AVPlayerItem(url: url))
    }

    /// `item` may carry audio (then pass `muted: false`).
    public init(item: AVPlayerItem, muted: Bool = true) {
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.suppressesPlayerRendering = true
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = muted
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
    }

    public func frame(at t: Double) -> (pb: CVPixelBuffer, changed: Bool)? {
        let itemTime = CMTime(seconds: max(t, 0), preferredTimescale: 6000)
        if output.hasNewPixelBuffer(forItemTime: itemTime),
           let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            last = pb
            return (pb, true)
        }
        guard let last else { return nil }
        return (last, false)
    }

    /// True when a decoded frame for `t` is waiting (does not consume it).
    public func hasNewFrame(at t: Double) -> Bool {
        output.hasNewPixelBuffer(forItemTime: CMTime(seconds: max(t, 0), preferredTimescale: 6000))
    }

    /// Frame-accurate seek; `completion` runs on the main queue once the player is there.
    public func seek(to t: Double, completion: (() -> Void)? = nil) {
        player.seek(to: CMTime(seconds: max(t, 0), preferredTimescale: 6000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async { completion?() }
        }
    }
}
