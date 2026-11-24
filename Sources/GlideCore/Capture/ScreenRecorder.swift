import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Captures one display or window without the cursor via ScreenCaptureKit and writes HEVC with the real
/// (variable) frame timestamps. Sample PTS are on the host-time clock. Optionally also captures
/// system audio (excluding Glide's own sounds) into an `AudioTrackWriter`.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let queue = DispatchQueue(label: "glide.capture.screen", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "glide.capture.system-audio", qos: .userInteractive)
    private var systemAudio: AudioTrackWriter?
    private var config: SCStreamConfiguration?

    // Accessed only on `queue`.
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var stopped = false
    private(set) var framesWritten = 0
    private(set) var framesDropped = 0
    private(set) var streamError: Error?

    /// `sourceRect` (display-local points) crops the display, e.g. to a window; nil = whole display.
    func start(filter: SCContentFilter, sourceRect: CGRect?, width: Int, height: Int, url: URL,
               systemAudio: AudioTrackWriter? = nil) async throws {
        self.systemAudio = systemAudio
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: RawVideoFormat.writerSettings(width: width, height: height))
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? GlideError.message("Cannot start the screen writer") }
        self.writer = writer; self.input = input; self.adaptor = adaptor

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.queueDepth = 8
        if let sourceRect {
            // Window recording: the display filtered down to that one window, cropped to it. (Capturing
            // the window itself, desktop-independent, makes macOS badge its title bar as shared.)
            config.sourceRect = sourceRect
            config.ignoreShadowsDisplay = true // the renderer draws its own shadow
            config.backgroundColor = CGColor.clear
            self.config = config
        }
        config.presenterOverlayPrivacyAlertSetting = .never
        config.capturesAudio = systemAudio != nil
        if systemAudio != nil {
            config.sampleRate = Int(AudioTrackWriter.sampleRate)
            config.channelCount = 2
            config.excludesCurrentProcessAudio = true
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if systemAudio != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
        try await stream.startCapture()
        self.stream = stream
    }

    /// Moves the crop (window recordings, when the window moves or is resized).
    func updateSourceRect(_ rect: CGRect) {
        guard let stream, let config else { return }
        config.sourceRect = rect
        stream.updateConfiguration(config) { error in
            if let error { NSLog("Glide: updating the capture rect failed: \(error)") }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            // Audio PTS are on the host clock, like the screen frames.
            systemAudio?.append(sb, hostTime: CMSampleBufferGetPresentationTimeStamp(sb).seconds)
            return
        }
        guard type == .screen, !stopped, CMSampleBufferIsValid(sb) else { return }
        // Only complete frames carry new content (SCK also sends idle/blank status buffers).
        guard let infos = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = infos.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb),
              let writer, let input, let adaptor else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if let last = lastPTS, pts <= last { return }
        if firstPTS == nil {
            writer.startSession(atSourceTime: pts)
            firstPTS = pts
        }
        ColorTags.apply709(pb)
        if input.isReadyForMoreMediaData, adaptor.append(pb, withPresentationTime: pts) {
            framesWritten += 1
            lastPTS = pts
        } else {
            framesDropped += 1
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.streamError = error }
        NSLog("Glide: capture stream stopped with error: \(error)")
    }

    /// Stops capture and finalizes the file. Returns the first frame's PTS (host clock).
    func stop(endTime: CMTime) async throws -> (firstPTS: CMTime, frames: Int, dropped: Int) {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        let state: (CMTime?, CMTime?, Int, Int, Error?) = queue.sync {
            stopped = true
            return (firstPTS, lastPTS, framesWritten, framesDropped, streamError)
        }
        guard let writer, let input else { throw GlideError.message("Recorder was not started") }
        guard let first = state.0, let last = state.1 else {
            writer.cancelWriting()
            throw state.4 ?? GlideError.message("No screen frames were captured. Check the Screen Recording permission.")
        }
        input.markAsFinished()
        // The movie lasts until stop, even if the screen was static at the end.
        let end = CMTimeMaximum(endTime, CMTimeAdd(last, CMTime(value: 1, timescale: 60)))
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? GlideError.message("Finishing the screen recording failed") }
        return (first, state.2, state.3)
    }
}
