import AVFoundation
import CoreMedia

/// Writes captured audio to a 48 kHz stereo 16-bit CAF, placing every buffer by its host-clock
/// timestamp: sample `i` of the file is at host time `anchor + i / 48000`. Gaps (e.g. silence where
/// the source delivered nothing, or dropped buffers) are filled with silence and overlaps are
/// trimmed, so the file never drifts from the screen video by more than `tolerance`.
/// Thread-safe (appends are serialized internally).
final class AudioTrackWriter {
    static let sampleRate = 48_000.0
    /// Max deviation (frames) between where a buffer belongs and where it would be written
    /// contiguously before re-anchoring (10 ms).
    static let tolerance: AVAudioFramePosition = 480

    let url: URL
    let anchorHostTime: Double
    let format = AVAudioFormat(standardFormatWithSampleRate: AudioTrackWriter.sampleRate, channels: 2)!
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let lock = NSLock()
    private(set) var framesWritten: AVAudioFramePosition = 0
    private(set) var buffersReceived = 0
    private(set) var firstHostTime: Double?

    init(url: URL, anchorHostTime: Double) throws {
        self.url = url
        self.anchorHostTime = anchorHostTime
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// `hostTime`: host-clock seconds of the buffer's first sample.
    func append(_ sb: CMSampleBuffer, hostTime: Double) {
        guard CMSampleBufferIsValid(sb), let fd = CMSampleBufferGetFormatDescription(sb) else { return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0 else { return }
        let inFormat = AVAudioFormat(cmAudioFormatDescription: fd)
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return }
        inBuf.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames),
                                                           into: inBuf.mutableAudioBufferList) == noErr else { return }
        append(inBuf, hostTime: hostTime)
    }

    func append(_ inBuf: AVAudioPCMBuffer, hostTime: Double) {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        buffersReceived += 1
        if firstHostTime == nil { firstHostTime = hostTime }
        guard let out = convert(inBuf), out.frameLength > 0 else { return }

        // Where this buffer belongs vs. where the file currently ends.
        let pos = AVAudioFramePosition(((hostTime - anchorHostTime) * Self.sampleRate).rounded())
        let drift = pos - framesWritten
        var skip: AVAudioFramePosition = 0
        if drift > Self.tolerance {
            writeSilence(frames: drift, to: file)
        } else if drift < -Self.tolerance {
            skip = min(-drift, AVAudioFramePosition(out.frameLength))
        }
        let n = AVAudioFrameCount(AVAudioFramePosition(out.frameLength) - skip)
        guard n > 0 else { return }
        if skip > 0 {
            guard let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { return }
            part.frameLength = n
            for c in 0..<Int(format.channelCount) {
                part.floatChannelData![c].update(from: out.floatChannelData![c] + Int(skip), count: Int(n))
            }
            write(part, to: file)
        } else {
            write(out, to: file)
        }
    }

    /// Closes the file. Returns false if nothing was ever written (the file is deleted).
    @discardableResult
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        file = nil // AVAudioFile closes on deinit
        if framesWritten == 0 { try? FileManager.default.removeItem(at: url); return false }
        return true
    }

    // MARK: Private

    private func write(_ buf: AVAudioPCMBuffer, to file: AVAudioFile) {
        do {
            try file.write(from: buf)
            framesWritten += AVAudioFramePosition(buf.frameLength)
        } catch {
            NSLog("Glide: audio write failed: \(error)")
        }
    }

    private func writeSilence(frames: AVAudioFramePosition, to file: AVAudioFile) {
        var left = frames
        let chunk: AVAudioFrameCount = 4800
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
        for c in 0..<Int(format.channelCount) { buf.floatChannelData![c].update(repeating: 0, count: Int(chunk)) }
        while left > 0 {
            buf.frameLength = AVAudioFrameCount(min(left, AVAudioFramePosition(chunk)))
            write(buf, to: file)
            left -= AVAudioFramePosition(buf.frameLength)
        }
    }

    /// Converts any PCM input to 48 kHz stereo float (mono is duplicated to both channels).
    private func convert(_ inBuf: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let inFormat = inBuf.format
        if inFormat == format { return inBuf }
        if converter == nil || converterInput != inFormat {
            converter = AVAudioConverter(from: inFormat, to: format)
            converter?.channelMap = inFormat.channelCount == 1 ? [0, 0] : [0, 1]
            converterInput = inFormat
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / inFormat.sampleRate
        let cap = AVAudioFrameCount((Double(inBuf.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        let status = converter.convert(to: out, error: &err) { _, outStatus in
            if fed { outStatus.pointee = .noDataNow; return nil }
            fed = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if status == .error { NSLog("Glide: audio conversion failed: \(String(describing: err))"); return nil }
        return out
    }
}
