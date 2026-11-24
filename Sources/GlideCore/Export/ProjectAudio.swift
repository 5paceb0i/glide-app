import AVFoundation

/// Builds AVCompositions from a project's recorded media, for the preview player and for export.
public enum ProjectAudio {
    static let timescale: CMTimeScale = 48_000

    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: timescale) }

    /// Inserts the part of `track` (whose time 0 is at recording time `startTime`) that covers recording
    /// times [a, b] into `dest`, so recording time `a` lands at composition time 0.
    static func insert(_ track: AVAssetTrack, startTime: Double, recording a: Double, _ b: Double,
                       into dest: AVMutableCompositionTrack) async throws {
        let dur = try await track.load(.timeRange).end.seconds
        let from = max(a, startTime), to = min(b, startTime + dur)
        guard to - from > 1e-3 else { return }
        try dest.insertTimeRange(CMTimeRange(start: time(from - startTime), end: time(to - startTime)), of: track, at: time(from - a))
    }

    /// Audio tracks of the project as composition tracks, keyed by kind.
    static func addAudio(project: GlideProject, to comp: AVMutableComposition, recording a: Double, _ b: Double) async throws -> [String: CMPersistentTrackID] {
        var ids: [String: CMPersistentTrackID] = [:]
        for t in project.manifest.audioTracks {
            let url = project.fileURL(t)
            // Keep the asset alive while using its track (tracks only weakly reference their asset).
            let asset = AVURLAsset(url: url)
            guard FileManager.default.fileExists(atPath: url.path),
                  let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let dest = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            try await insert(src, startTime: t.startTime, recording: a, b, into: dest)
            withExtendedLifetime(asset) {}
            ids[t.kind] = dest.trackID
        }
        return ids
    }

    public static func audioMix(edits: ProjectEdits, trackIDs: [String: CMPersistentTrackID]) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = trackIDs.map { kind, id in
            let p = AVMutableAudioMixInputParameters()
            p.trackID = id
            p.setVolume(Float(edits.volume(kind)), at: .zero)
            return p
        }
        return mix
    }

    /// Asset for the live preview: the screen video plus all audio, on the recording timeline
    /// (item time = recording time). Nil when the project has no audio (play `screen.mov` directly).
    /// Play it at the clip speed with `audioTimePitchAlgorithm = .spectral` to keep the pitch.
    public static func previewAsset(project: GlideProject) async throws -> (asset: AVAsset, trackIDs: [String: CMPersistentTrackID])? {
        let screenAsset = AVURLAsset(url: project.screenURL)
        guard !project.manifest.audioTracks.isEmpty,
              let screen = try await screenAsset.loadTracks(withMediaType: .video).first else { return nil }
        let comp = AVMutableComposition()
        guard let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try v.insertTimeRange(try await screen.load(.timeRange), of: screen, at: .zero)
        withExtendedLifetime(screenAsset) {}
        let ids = try await addAudio(project: project, to: comp, recording: 0, project.manifest.duration)
        guard !ids.isEmpty else { return nil }
        return (comp.copy() as! AVComposition, ids)
    }

    /// The webcam movie placed on the recording timeline (item time = recording time), for a second
    /// preview player. Nil without a webcam.
    public static func webcamAsset(project: GlideProject) async throws -> AVAsset? {
        guard let cam = project.manifest.webcam else { return nil }
        let asset = AVURLAsset(url: project.fileURL(cam))
        guard FileManager.default.fileExists(atPath: asset.url.path),
              let src = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let comp = AVMutableComposition()
        guard let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try await insert(src, startTime: cam.startTime, recording: 0, project.manifest.duration + 1, into: v)
        withExtendedLifetime(asset) {}
        return comp.copy() as! AVComposition
    }

    /// Audio for export: the trimmed range, time-scaled to the clip speed (composition time = output
    /// time). Nil when there is nothing audible.
    public static func exportComposition(project: GlideProject, fps: Double) async throws
        -> (asset: AVComposition, tracks: [AVAssetTrack], mix: AVAudioMix)? {
        let e = project.edits
        let tracks = project.manifest.audioTracks.filter { e.volume($0.kind) > 0 }
        guard !tracks.isEmpty else { return nil }
        let r = e.range(duration: project.manifest.duration, fps: fps)
        let comp = AVMutableComposition()
        var p = project
        p.manifest.audio = tracks
        let ids = try await addAudio(project: p, to: comp, recording: r.start, r.end)
        guard !ids.isEmpty else { return nil }
        let speed = e.playbackSpeed
        if speed != 1 {
            let len = r.end - r.start
            comp.scaleTimeRange(CMTimeRange(start: .zero, duration: time(len)), toDuration: time(len / speed))
        }
        let asset = comp.copy() as! AVComposition
        return (asset, try await asset.loadTracks(withMediaType: .audio), audioMix(edits: e, trackIDs: ids))
    }
}

/// Peak envelope of an audio file, for drawing waveforms.
public struct Waveform {
    /// Peaks (0…1, max |sample| over channels) per bin.
    public let peaks: [Float]
    public let binsPerSecond: Double
    /// Recording time of bin 0.
    public let startTime: Double

    public func peak(from t0: Double, to t1: Double) -> Float {
        let i0 = max(Int(((t0 - startTime) * binsPerSecond).rounded(.down)), 0)
        let i1 = min(Int(((t1 - startTime) * binsPerSecond).rounded(.up)), peaks.count)
        guard i0 < i1 else { return 0 }
        return peaks[i0..<i1].max() ?? 0
    }

    public static func load(url: URL, startTime: Double, binsPerSecond: Double = 100) throws -> Waveform {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let perBin = max(Int(fmt.sampleRate / binsPerSecond), 1)
        let chunk = AVAudioFrameCount(perBin * 200)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk) else { throw GlideError.message("Waveform buffer") }
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(Double(file.length) / Double(perBin)) + 1)
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            guard n > 0, let data = buf.floatChannelData else { break }
            var i = 0
            while i < n {
                let end = min(i + perBin, n)
                var m: Float = 0
                for c in 0..<Int(fmt.channelCount) {
                    let p = data[c]
                    for j in i..<end { m = max(m, abs(p[j])) }
                }
                peaks.append(min(m, 1))
                i = end
            }
        }
        return Waveform(peaks: peaks, binsPerSecond: fmt.sampleRate / Double(perBin), startTime: startTime)
    }
}
