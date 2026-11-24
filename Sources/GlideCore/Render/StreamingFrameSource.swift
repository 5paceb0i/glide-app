import AVFoundation
import CoreVideo

/// Frame source for a secondary video (the webcam) in the live preview. It has no clock of its own:
/// a background thread decodes a few frames ahead of the most recently requested time, and
/// restarts at the new position on a seek (backward, or a jump far ahead). So it follows the main
/// player exactly at any playback speed, and never shows a frame from the wrong time.
public final class StreamingFrameSource: FrameSource {
    private let decoder: Decoder

    /// Called on the decoder thread whenever a new frame was decoded (e.g. to redraw while paused).
    public var onFrameDecoded: (() -> Void)? {
        get { decoder.onFrameDecoded }
        set { decoder.onFrameDecoded = newValue }
    }

    public init(url: URL) {
        decoder = Decoder(url: url)
    }

    deinit { decoder.cancel() }

    public func frame(at t: Double) -> (pb: CVPixelBuffer, changed: Bool)? { decoder.frame(at: t) }

    /// True when the frame for `t` is decoded and known to be the latest one at or before `t`.
    public func isReady(at t: Double) -> Bool { decoder.isReady(at: t) }

    /// Timestamp of the frame last returned by `frame(at:)` (for diagnostics/tests).
    public var shownFrameTime: Double? { decoder.shownTime }
}

private final class Decoder {
    let url: URL
    var onFrameDecoded: (() -> Void)?

    /// Frames kept decoded ahead of the requested time.
    private let maxAhead = 8
    /// Seeking forward by more than this restarts decoding instead of decoding through.
    private let jumpAhead = 1.5

    private let cond = NSCondition()
    // Guarded by `cond`.
    private var frames: [(t: Double, pb: CVPixelBuffer)] = []
    private var wanted = 0.0
    private var restartAt: Double?
    private var readerStart = 0.0
    private var generation = 0
    private var atEnd = false
    private var cancelled = false
    private var started = false
    private var shown: (t: Double, pb: CVPixelBuffer)?

    init(url: URL) { self.url = url }

    func cancel() {
        cond.lock(); cancelled = true; cond.broadcast(); cond.unlock()
    }

    func frame(at t: Double) -> (pb: CVPixelBuffer, changed: Bool)? {
        cond.lock(); defer { cond.unlock() }
        let previous = wanted
        wanted = t
        if !started {
            started = true
            requestRestart(at: t)
            let thread = Thread { [self] in run() }
            thread.qualityOfService = .userInitiated
            thread.start()
        } else {
            // Backward past what we still hold, or far ahead of what is decoded: start over at `t`.
            let backward = t < previous - 1e-3 && (frames.first.map { $0.t > t + 1e-6 } ?? true)
            let decodedUpTo = frames.last?.t ?? max(readerStart, shown?.t ?? readerStart)
            if backward || t > decodedUpTo + jumpAhead { requestRestart(at: t) }
        }
        // Drop frames that a later frame (still ≤ t) supersedes.
        while frames.count >= 2, frames[1].t <= t + 1e-6 { frames.removeFirst() }
        cond.broadcast()
        if let f = frames.first, f.t <= t + 1e-6 {
            let changed = shown?.t != f.t
            shown = f
            return (f.pb, changed)
        }
        // Not decoded yet (just seeked): keep showing the previous frame rather than nothing.
        return shown.map { ($0.pb, false) }
    }

    var shownTime: Double? {
        cond.lock(); defer { cond.unlock() }
        return shown?.t
    }

    func isReady(at t: Double) -> Bool {
        cond.lock(); defer { cond.unlock() }
        guard restartAt == nil, let i = frames.lastIndex(where: { $0.t <= t + 1e-6 }) else { return false }
        return i + 1 < frames.count || atEnd
    }

    private func requestRestart(at t: Double) {
        restartAt = t
        frames.removeAll()
        atEnd = false
        generation += 1
    }

    private func makeReader(at t: Double) -> (AVAssetReader, AVAssetReaderTrackOutput, AVAsset)? {
        let asset = AVURLAsset(url: url)
        let sema = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        Task {
            track = try? await asset.loadTracks(withMediaType: .video).first
            sema.signal()
        }
        sema.wait()
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return nil }
        // Decoding begins at the keyframe before `t`, so the frame on screen at `t` is included.
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(t, 0), preferredTimescale: 600), duration: .positiveInfinity)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return nil }
        return (reader, output, asset)
    }

    /// Decoder thread.
    private func run() {
        var current: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, asset: AVAsset)?
        while true {
            cond.lock()
            while !cancelled && restartAt == nil
                    && (current == nil || atEnd || (frames.count >= maxAhead && frames.last!.t > wanted)) {
                cond.wait()
            }
            if cancelled { cond.unlock(); current?.reader.cancelReading(); return }
            if let r = restartAt {
                restartAt = nil
                readerStart = r
                cond.unlock()
                current?.reader.cancelReading()
                current = makeReader(at: r)
                if current == nil { cond.lock(); atEnd = true; cond.unlock() }
                continue
            }
            let gen = generation
            cond.unlock()

            let sb = current!.output.copyNextSampleBuffer()

            cond.lock()
            if gen != generation { cond.unlock(); continue } // a seek happened meanwhile
            if let sb, let pb = CMSampleBufferGetImageBuffer(sb) {
                let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                if frames.last.map({ t > $0.t }) ?? true { frames.append((t, pb)) }
                // Decoding from the keyframe up to the playhead: keep only the latest frame ≤ it.
                while frames.count >= 2, frames[1].t <= wanted + 1e-6 { frames.removeFirst() }
            } else if sb == nil {
                atEnd = true
            }
            cond.broadcast()
            cond.unlock()
            onFrameDecoded?()
        }
    }
}
