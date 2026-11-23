import AVFoundation
import CoreVideo
import VideoToolbox

public struct ExportStats {
    public var frames: Int
    public var duration: Double
    public var wallSeconds: Double
    public var averageSamples: Double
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
        for i in 0..<count {
            if isCancelled?() == true {
                writer.cancelWriting()
                throw CancellationError()
            }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? GlideError.message("No pixel buffer pool") }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            guard let pb = pbOut else { throw GlideError.message("Pixel buffer alloc failed") }
            ColorTags.apply709(pb)
            let stats = try renderer.renderFrame(index: i, into: pb)
            totalSamples += stats.samples
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed { throw writer.error ?? GlideError.message("Writer failed") }
                usleep(500)
            }
            guard adaptor.append(pb, withPresentationTime: pts(i)) else {
                throw writer.error ?? GlideError.message("Append failed at frame \(i)")
            }
            if i % 30 == 0 || i == count - 1 { progress?(Double(i + 1) / Double(count)) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: pts(count))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? GlideError.message("Export failed") }
        return ExportStats(frames: count, duration: Double(count) / settings.fps,
                           wallSeconds: Date().timeIntervalSince(start),
                           averageSamples: Double(totalSamples) / Double(count))
    }
}
