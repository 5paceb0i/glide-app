import AVFoundation
import CoreVideo
import Metal
import VideoToolbox

public struct ExportStats {
    public var frames: Int
    public var duration: Double
    public var wallSeconds: Double
    public var averageSamples: Double
    /// Seconds spent waiting for the GPU, and for the encoder to accept frames.
    public var gpuWait: Double = 0
    public var encoderWait: Double = 0
    public var realtimeFactor: Double { duration / max(wallSeconds, 1e-9) }
}

public enum Exporter {
    /// Constant-frame-rate output: frames at i / fps for i in 0..<count.
    public static func frameCount(duration: Double, fps: Double) -> Int {
        max(1, Int((duration * fps).rounded()))
    }

    public static func outputSettings(_ s: RenderSettings) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: s.effectiveBitrate,
            AVVideoExpectedSourceFrameRateKey: s.fps,
            AVVideoMaxKeyFrameIntervalKey: Int(s.fps * 2),
            AVVideoAllowFrameReorderingKey: true,
        ]
        let codec: AVVideoCodecType
        if s.codec == "hevc" {
            codec = .hevc
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        } else {
            codec = .h264
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: s.outputWidth,
            AVVideoHeightKey: s.outputHeight,
            AVVideoColorPropertiesKey: ColorTags.videoColorProperties,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    /// Renders the whole project to `url` (.mp4 or .mov). `progress` is called with 0…1 from the rendering thread.
    @discardableResult
    public static func export(project: GlideProject, settings: RenderSettings, to url: URL,
                              progress: ((Double) -> Void)? = nil,
                              isCancelled: (() -> Bool)? = nil) async throws -> ExportStats {
        let start = Date()
        let renderer = try await Renderer(project: project, settings: settings)
        try? FileManager.default.removeItem(at: url)
        let fileType: AVFileType = url.pathExtension.lowercased() == "mov" ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings(settings))
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: RawVideoFormat.bgraBufferAttributes(width: settings.outputWidth, height: settings.outputHeight))
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? GlideError.message("Cannot start writing") }
        writer.startSession(atSourceTime: .zero)

        let count = renderer.frameCount
        // Exact rational timestamps (e.g. 60 fps → 1/60 s steps).
        let timescale = CMTimeScale(max(600, Int(settings.fps.rounded()) * 100))
        func pts(_ i: Int) -> CMTime { CMTime(value: CMTimeValue((Double(i) * Double(timescale) / settings.fps).rounded()), timescale: timescale) }

        var totalSamples = 0
        var gpuWait = 0.0, encoderWait = 0.0
        var inFlight: [(index: Int, cb: MTLCommandBuffer, pb: CVPixelBuffer)] = []
        let maxInFlight = 3

        func appendOldest() throws {
            let f = inFlight.removeFirst()
            let w0 = Date()
            f.cb.waitUntilCompleted()
            gpuWait += Date().timeIntervalSince(w0)
            let w1 = Date()
            if let err = f.cb.error { throw err }
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? GlideError.message("Writer failed") }
                usleep(500)
            }
            encoderWait += Date().timeIntervalSince(w1)
            guard adaptor.append(f.pb, withPresentationTime: pts(f.index)) else {
                throw writer.error ?? GlideError.message("Append failed at frame \(f.index)")
            }
            if f.index % 30 == 0 || f.index == count - 1 { progress?(Double(f.index + 1) / Double(count)) }
        }

        for i in 0..<count {
            if isCancelled?() == true {
                inFlight.forEach { $0.cb.waitUntilCompleted() }
                writer.cancelWriting()
                throw CancellationError()
            }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? GlideError.message("No pixel buffer pool") }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            guard let pb = pbOut else { throw GlideError.message("Pixel buffer alloc failed") }
            ColorTags.apply709(pb)
            let (cb, stats) = try renderer.encodeFrame(index: i, into: pb)
            totalSamples += stats.samples
            inFlight.append((i, cb, pb))
            if inFlight.count >= maxInFlight { try appendOldest() }
        }
        while !inFlight.isEmpty { try appendOldest() }
        input.markAsFinished()
        writer.endSession(atSourceTime: pts(count))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? GlideError.message("Export failed") }
        return ExportStats(frames: count, duration: Double(count) / settings.fps,
                           wallSeconds: Date().timeIntervalSince(start),
                           averageSamples: Double(totalSamples) / Double(count), gpuWait: gpuWait, encoderWait: encoderWait)
    }
}
