import AVFoundation
import Foundation
import Speech

/// Speech to text for captions, on this Mac only (Apple's on-device speech recognition): the
/// audio never leaves the computer.
public enum Transcriber {
    /// Languages speech recognition supports, sorted by name in the user's language.
    public static func languages() -> [Locale] {
        SFSpeechRecognizer.supportedLocales().sorted {
            name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending
        }
    }

    public static func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// The user's language if speech recognition supports it, else US English.
    public static var defaultLanguage: String {
        let ids = Set(SFSpeechRecognizer.supportedLocales().map(\.identifier))
        let cur = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        if ids.contains(cur) { return cur }
        if let lang = Locale.current.language.languageCode?.identifier,
           let match = ids.sorted().first(where: { $0.hasPrefix(lang + "-") }) { return match }
        return "en-US"
    }

    /// Asks for Speech Recognition access the first time; true if granted.
    public static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Transcribes `track` of `project` in `language` (e.g. "en-US"). Word times are recording seconds.
    public static func transcribe(project: GlideProject, track: MediaTrack, language: String) async throws -> Transcript {
        guard await authorize() else {
            throw GlideError.message("Glide doesn't have access to speech recognition. Allow it in System Settings › Privacy & Security › Speech Recognition.")
        }
        let locale = Locale(identifier: language)
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw GlideError.message("Speech recognition doesn't support \(name(locale)).")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw GlideError.message("\(name(locale)) can't be transcribed on this Mac yet. Turn on Dictation in System Settings › Keyboard for this language, wait for it to download, then try again.")
        }
        // Quiet speech is recognised worse: hand the recogniser a levelled mono copy.
        let source = project.fileURL(track)
        let levelled = try? await Task.detached(priority: .userInitiated) { try levelledAudio(source) }.value
        defer { if let levelled { try? FileManager.default.removeItem(at: levelled) } }
        let request = SFSpeechURLRecognitionRequest(url: levelled ?? source)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation

        let collector = Collector(offset: track.startTime)
        let words: [Transcript.Word] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                collector.continuation = c
                collector.task = recognizer.recognitionTask(with: request, delegate: collector)
            }
        } onCancel: {
            collector.cancel()
        }
        return Transcript(locale: language, source: track.kind, words: words)
    }

    /// Target loudness of speech (RMS of the active parts) and the most it is raised.
    static let targetRMS: Float = 0.1
    static let maxGain: Float = 10

    /// The gain that brings the speech in `samples` (mono) to `targetRMS`: the mean RMS of the
    /// 50 ms windows above the noise floor; never below 1 (only quiet audio is raised).
    static func levelGain(rmsOfActiveWindows rms: [Float]) -> Float {
        let active = rms.filter { $0 > 0.003 }
        guard !active.isEmpty else { return 1 }
        let mean = active.reduce(0, +) / Float(active.count)
        return min(max(targetRMS / mean, 1), maxGain)
    }

    /// A temporary mono copy of `url` with its speech level raised to `targetRMS` (peaks
    /// soft-limited). Two passes: measure, then write.
    static func levelledAudio(_ url: URL) throws -> URL {
        let input = try AVAudioFile(forReading: url)
        let fmt = input.processingFormat
        let chunk: AVAudioFrameCount = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk),
              let mono = AVAudioFormat(standardFormatWithSampleRate: fmt.sampleRate, channels: 1),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: chunk) else { throw GlideError.message("Audio buffer") }
        let channels = Int(fmt.channelCount)
        let window = max(Int(fmt.sampleRate * 0.05), 1)

        func downmix(_ b: AVAudioPCMBuffer, into o: AVAudioPCMBuffer) {
            let n = Int(b.frameLength)
            o.frameLength = AVAudioFrameCount(n)
            guard let src = b.floatChannelData, let dst = o.floatChannelData?[0] else { return }
            for i in 0..<n {
                var v: Float = 0
                for c in 0..<channels { v += src[c][i] }
                dst[i] = v / Float(channels)
            }
        }

        // Pass 1: RMS per window.
        var rms: [Float] = []
        var acc: Float = 0, count = 0
        while input.framePosition < input.length {
            try input.read(into: buf, frameCount: chunk)
            guard buf.frameLength > 0 else { break }
            downmix(buf, into: out)
            let p = out.floatChannelData![0]
            for i in 0..<Int(out.frameLength) {
                acc += p[i] * p[i]; count += 1
                if count == window { rms.append(sqrt(acc / Float(count))); acc = 0; count = 0 }
            }
        }
        let gain = levelGain(rmsOfActiveWindows: rms)

        // Pass 2: write the levelled copy.
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("glide-speech-\(UUID().uuidString).caf")
        let output = try AVAudioFile(forWriting: dest, settings: mono.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        input.framePosition = 0
        while input.framePosition < input.length {
            try input.read(into: buf, frameCount: chunk)
            guard buf.frameLength > 0 else { break }
            downmix(buf, into: out)
            let p = out.floatChannelData![0]
            for i in 0..<Int(out.frameLength) { p[i] = AudioGain.limit(p[i] * gain) }
            try output.write(from: out)
        }
        return dest
    }

    /// Gathers the final results. Recognition can split long audio into several results, each
    /// covering one stretch of speech; a result replaces the words from its first word on.
    private final class Collector: NSObject, SFSpeechRecognitionTaskDelegate, @unchecked Sendable {
        let offset: Double
        var continuation: CheckedContinuation<[Transcript.Word], Error>?
        var task: SFSpeechRecognitionTask?
        private var words: [Transcript.Word] = []
        private let lock = NSLock()

        init(offset: Double) { self.offset = offset }

        func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishRecognition result: SFSpeechRecognitionResult) {
            let segs = result.bestTranscription.segments
            guard let first = segs.first else { return }
            lock.lock(); defer { lock.unlock() }
            let t0 = offset + first.timestamp
            words.removeAll { $0.start >= t0 - 0.001 }
            for s in segs {
                words.append(Transcript.Word(text: s.substring, start: offset + s.timestamp, end: offset + s.timestamp + s.duration))
            }
        }

        func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishSuccessfully successfully: Bool) {
            lock.lock()
            let c = continuation, w = words
            continuation = nil
            lock.unlock()
            guard let c else { return }
            if successfully || !w.isEmpty {
                c.resume(returning: w)
            } else if let e = task.error as NSError?, e.code == 1110 || e.code == 203 {
                c.resume(returning: []) // no speech in the audio
            } else if task.isCancelled {
                c.resume(throwing: CancellationError())
            } else {
                c.resume(throwing: GlideError.message("Speech recognition failed: \(task.error?.localizedDescription ?? "unknown error")"))
            }
        }

        func cancel() {
            task?.cancel()
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(throwing: CancellationError())
        }
    }
}
