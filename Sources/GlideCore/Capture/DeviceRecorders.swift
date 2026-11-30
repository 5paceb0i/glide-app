import AVFoundation
import CoreMedia

/// Microphones and cameras available for recording.
public enum CaptureDevices {
    public struct Device: Identifiable, Hashable {
        public let id: String
        public let name: String
    }

    public static var microphones: [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    public static var cameras: [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    public static var defaultMicrophoneID: String? { AVCaptureDevice.default(for: .audio)?.uniqueID }
    public static var defaultCameraID: String? { AVCaptureDevice.default(for: .video)?.uniqueID }

    /// True for a (nearly) black camera frame, as cameras send while starting up. Expects 420v/420f.
    public static func isWarmingUp(_ pb: CVPixelBuffer) -> Bool { WebcamRecorder.meanLuma(pb) < 24 }

    static func device(id: String?, type: AVMediaType) -> AVCaptureDevice? {
        if let id, let d = AVCaptureDevice(uniqueID: id) { return d }
        return AVCaptureDevice.default(for: type)
    }
}

/// Host-clock time of a capture-session sample.
private func hostTime(_ sb: CMSampleBuffer, session: AVCaptureSession) -> CMTime {
    let pts = CMSampleBufferGetPresentationTimeStamp(sb)
    guard let clock = session.synchronizationClock else { return pts }
    return CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
}

/// Records a microphone into an `AudioTrackWriter`.
final class MicRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let writer: AudioTrackWriter
    let deviceName: String
    private let queue = DispatchQueue(label: "glide.capture.mic", qos: .userInteractive)

    init(deviceID: String?, writer: AudioTrackWriter) throws {
        guard let device = CaptureDevices.device(id: deviceID, type: .audio) else {
            throw GlideError.message("No microphone found.")
        }
        self.writer = writer
        deviceName = device.localizedName
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw GlideError.message("Cannot record from \(device.localizedName).")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
    }

    /// Blocks until the device is running (call off the main thread).
    func start() { session.startRunning() }
    func stop() { session.stopRunning() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        writer.append(sb, hostTime: hostTime(sb, session: session).seconds)
    }
}

/// Records a camera to an H.264 movie with the real (variable) frame times, on the host clock.
final class WebcamRecorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let url: URL
    let deviceName: String
    private let queue = DispatchQueue(label: "glide.capture.webcam", qos: .userInteractive)

    // Accessed only on `queue`.
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInputPixelBufferAdaptor?
    private var firstHost: CMTime?
    private var lastHost: CMTime?
    private var stopped = false
    private(set) var frames = 0
    /// Cameras send a few black frames while starting up (exposure settling). Those are dropped
    /// until the picture is no longer black, or after `warmUpLimit` s (dark room, covered lens).
    private var warmedUp = false
    private var firstSeen: Double?
    private let warmUpLimit = 1.0
    private(set) var droppedWarmUp = 0

    /// True once real (non-black) frames are being recorded.
    var isReady: Bool { queue.sync { warmedUp } }

    /// Waits until the camera delivers a usable picture (or `timeout` s), so the recording doesn't
    /// start with a black or missing webcam.
    func waitUntilReady(timeout: Double = 2.5) async {
        let start = Date()
        while !isReady, Date().timeIntervalSince(start) < timeout {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Mean luma (0–255) of a 420v/420f buffer, sampled sparsely.
    static func meanLuma(_ pb: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferIsPlanar(pb), let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return 255 }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        for y in Swift.stride(from: 0, to: h, by: 12) {
            for x in Swift.stride(from: 0, to: w, by: 12) { sum += Int(p[y * stride + x]); n += 1 }
        }
        return n > 0 ? Double(sum) / Double(n) : 255
    }

    init(deviceID: String?, url: URL) throws {
        guard let device = CaptureDevices.device(id: deviceID, type: .video) else {
            throw GlideError.message("No camera found.")
        }
        self.url = url
        deviceName = device.localizedName
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        for preset in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
            break
        }
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw GlideError.message("Cannot record from \(device.localizedName).")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
    }

    func start() { session.startRunning() }

    /// Stops and finalizes the movie. Returns the host time of its first frame, or nil if no frames arrived.
    func stop() async -> CMTime? {
        session.stopRunning()
        let state: (AVAssetWriter?, CMTime?, CMTime?) = queue.sync {
            stopped = true
            return (writer, firstHost, lastHost)
        }
        guard let writer = state.0, let first = state.1, let last = state.2 else {
            state.0?.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        writer.inputs.forEach { $0.markAsFinished() }
        writer.endSession(atSourceTime: CMTimeAdd(last, CMTime(value: 1, timescale: 30)))
        await writer.finishWriting()
        if writer.status != .completed {
            NSLog("Glide: webcam recording failed: \(String(describing: writer.error))")
            return nil
        }
        return first
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopped, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let t = hostTime(sb, session: session)
        if let last = lastHost, t <= last { return }
        if !warmedUp {
            let now = t.seconds
            if firstSeen == nil { firstSeen = now }
            // Video-range black is 16; a real (even dim) scene is well above it.
            if Self.meanLuma(pb) < 24 && now - firstSeen! < warmUpLimit {
                droppedWarmUp += 1
                return
            }
            warmedUp = true
        }
        if writer == nil {
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            do {
                try? FileManager.default.removeItem(at: url)
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                let wi = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: w, AVVideoHeightKey: h,
                    AVVideoColorPropertiesKey: ColorTags.videoColorProperties,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: Double(w * h) * 30 * 0.12,
                        AVVideoExpectedSourceFrameRateKey: 30,
                        // Keyframe every second: fast seeking in the editor.
                        AVVideoMaxKeyFrameIntervalKey: 30,
                    ],
                ])
                wi.expectsMediaDataInRealTime = true
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: wi, sourcePixelBufferAttributes: nil)
                writer.add(wi)
                guard writer.startWriting() else { throw writer.error ?? GlideError.message("Cannot start the webcam writer") }
                writer.startSession(atSourceTime: t)
                self.writer = writer
                input = adaptor
                firstHost = t
            } catch {
                NSLog("Glide: webcam writer: \(error)")
                stopped = true
                return
            }
        }
        guard let input, input.assetWriterInput.isReadyForMoreMediaData else { return }
        if input.append(pb, withPresentationTime: t) {
            lastHost = t
            frames += 1
        }
    }
}
