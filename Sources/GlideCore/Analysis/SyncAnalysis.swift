import AVFoundation
import CoreVideo

/// Measures audio/video sync from a flash + beep test signal (see `glide-sync`).
public enum SyncAnalysis {
    public static let beepFrequency = 1000.0

    // MARK: Audio

    /// Mono samples (mixed down, 48 kHz) of an audio file or of a movie's audio, from its time 0.
    public static func audioSamples(url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? GlideError.message("Cannot read audio") }
        var samples: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            let n = CMBlockBufferGetDataLength(bb) / 4
            var chunk = [Float](repeating: 0, count: n)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n * 4, destination: $0.baseAddress!) }
            samples += chunk
        }
        withExtendedLifetime(asset) {}
        return samples
    }

    /// Start times (seconds from sample 0) of tone bursts at `frequency`. Detection runs on 5 ms
    /// Goertzel windows with a threshold relative to the loudest burst, then each onset is refined
    /// to the first sample above 30 % of the burst's peak amplitude.
    public static func toneOnsets(_ x: [Float], rate: Double = 48_000, frequency: Double = beepFrequency,
                                  minGap: Double = 0.15) -> [Double] {
        let win = Int(rate * 0.005)
        let n = x.count / win
        guard n > 2 else { return [] }
        let w = 2 * Double.pi * frequency / rate
        let coeff = 2 * cos(w)
        var e = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var s1 = 0.0, s2 = 0.0
            for j in 0..<win {
                let s0 = Double(x[i * win + j]) + coeff * s1 - s2
                s2 = s1; s1 = s0
            }
            e[i] = sqrt(max(s1 * s1 + s2 * s2 - coeff * s1 * s2, 0)) * 2 / Double(win)
        }
        let peak = e.max() ?? 0
        guard peak > 0.003 else { return [] }
        let thr = peak * 0.3
        var onsets: [Double] = []
        var i = 1
        while i < n {
            if e[i] >= thr && e[i - 1] < thr {
                // Amplitude of this burst, then the first sample above 30 % of it.
                let a = max((i - 1) * win, 0)
                let end = min(a + Int(rate * 0.05), x.count)
                let amp = x[a..<end].map { abs($0) }.max() ?? 0
                var k = a
                while k < end && abs(x[k]) < amp * 0.3 { k += 1 }
                let t = Double(k) / rate
                if onsets.last.map({ t - $0 >= minGap }) ?? true { onsets.append(t) }
                i += max(Int(minGap * rate) / win - 1, 1)
                continue
            }
            i += 1
        }
        return onsets
    }

    // MARK: Video

    /// (time, mean luma 0…1) per decoded frame, sampled on a sparse grid. `region` (fractions of
    /// width/height) limits the area, e.g. the content area of a rendered export.
    public static func lumaSeries(url: URL, region: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) async throws -> [(t: Double, luma: Double)] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? GlideError.message("Cannot read video") }
        var series: [(Double, Double)] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let x0 = Int(region.minX * Double(W)), x1 = Int(region.maxX * Double(W))
            let y0 = Int(region.minY * Double(H)), y1 = Int(region.maxY * Double(H))
            let step = max(min(x1 - x0, y1 - y0) / 64, 1)
            var sum = 0.0, count = 0
            var y = y0
            while y < y1 {
                var x = x0
                while x < x1 {
                    let p = base + y * bpr + x * 4
                    sum += 0.0722 * Double(p[0]) + 0.7152 * Double(p[1]) + 0.2126 * Double(p[2])
                    count += 1
                    x += step
                }
                y += step
            }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            series.append((t, sum / Double(max(count, 1)) / 255))
        }
        withExtendedLifetime(asset) {}
        return series
    }

    /// Times of frames where the brightness jumps up (the first bright frame of each flash).
    public static func flashTimes(_ series: [(t: Double, luma: Double)], minGap: Double = 0.3) -> [Double] {
        guard series.count > 2 else { return [] }
        let sorted = series.map(\.luma).sorted()
        let lo = sorted[sorted.count / 20], hi = sorted[sorted.count * 19 / 20]
        let thr = max((hi - lo) * 0.4, 0.004)
        var out: [Double] = []
        for i in 1..<series.count where series[i].luma - series[i - 1].luma > thr {
            if out.last.map({ series[i].t - $0 >= minGap }) ?? true { out.append(series[i].t) }
        }
        return out
    }

    // MARK: Pairing

    public struct Offset: CustomStringConvertible {
        public var pairs: Int
        public var median: Double
        public var min: Double
        public var max: Double
        public var description: String {
            String(format: "%+.1f ms (median of %d; range %+.1f … %+.1f ms)", median * 1000, pairs, min * 1000, max * 1000)
        }
    }

    /// `b − a` for each `a` with a `b` within `window`; nil if nothing pairs up.
    public static func offset(reference a: [Double], _ b: [Double], window: Double = 0.25) -> Offset? {
        var d: [Double] = []
        for t in a {
            if let n = b.min(by: { abs($0 - t) < abs($1 - t) }), abs(n - t) <= window { d.append(n - t) }
        }
        guard !d.isEmpty else { return nil }
        d.sort()
        return Offset(pairs: d.count, median: d[d.count / 2], min: d.first!, max: d.last!)
    }
}
