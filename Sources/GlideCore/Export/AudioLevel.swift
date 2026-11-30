import AVFoundation

/// Automatic levelling of recorded audio. Speech for online video is usually mastered to about
/// −16 LUFS (Apple Podcasts −16, YouTube/Spotify −14), peaks under −1 dBFS. Glide measures each
/// track once and stores the gain that brings it there; the volume slider's 100 % is that level.
public enum AudioLevel {
    /// RMS of the active (non-silent) parts. Speech at ≈ −18 dBFS RMS is roughly −16 LUFS.
    public static let speechTarget = 0.126
    /// System audio sits lower (≈ −23 dBFS), under the voice.
    public static let systemTarget = 0.07
    public static let gainRange: ClosedRange<Double> = 0.5...8

    public static func target(kind: String) -> Double { kind == "mic" ? speechTarget : systemTarget }

    /// The gain that brings the active parts of `url` (power mean of 50 ms windows above the noise
    /// floor) to the target for `kind`; 1 for silence.
    public static func gain(url: URL, kind: String) throws -> Double {
        let rms = try windowRMS(url: url)
        return gain(rms: rms, target: target(kind: kind))
    }

    static func gain(rms: [Float], target: Double) -> Double {
        let active = rms.filter { $0 > 0.003 }
        guard !active.isEmpty else { return 1 }
        let power = active.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(active.count)
        return min(max(target / sqrt(power), gainRange.lowerBound), gainRange.upperBound)
    }

    /// RMS of each 50 ms window of the file, channels mixed to mono.
    static func windowRMS(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { throw GlideError.message("Audio buffer") }
        let channels = Int(fmt.channelCount)
        let window = max(Int(fmt.sampleRate * 0.05), 1)
        var out: [Float] = []
        var acc: Float = 0, count = 0
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: chunk)
            guard buf.frameLength > 0, let d = buf.floatChannelData else { break }
            for i in 0..<Int(buf.frameLength) {
                var v: Float = 0
                for c in 0..<channels { v += d[c][i] }
                v /= Float(channels)
                acc += v * v; count += 1
                if count == window { out.append(sqrt(acc / Float(count))); acc = 0; count = 0 }
            }
        }
        return out
    }
}
