import AVFoundation
import Foundation
import GlideCore

let usage = """
usage: glide-sync make <out.mp4> [--duration 20]
           A/V sync test video: a white flash + 1 kHz beep every second (starting at 1 s), exactly aligned.
           Play it (e.g. in QuickTime Player) while recording in Glide with system audio / mic / webcam on.
       glide-sync analyze <project.glide | video.mp4>
           Project: measures system audio, mic and webcam against the recorded screen flashes.
           Video: measures the beeps against the flashes in an exported video (and prints both).
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func fmt(_ ts: [Double]) -> String { ts.map { String(format: "%.3f", $0) }.joined(separator: " ") }

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { fail(usage) }

do {
    switch args[0] {
    case "make":
        var duration = 20.0
        if let i = args.firstIndex(of: "--duration"), i + 1 < args.count, let d = Double(args[i + 1]) { duration = d }
        try await makeTestVideo(url: URL(fileURLWithPath: args[1]), duration: duration)
        print("Wrote \(args[1]) (\(Int(duration)) s). Play it while recording, then run: glide-sync analyze <project>")
    case "analyze":
        let url = URL(fileURLWithPath: args[1])
        if url.pathExtension == "glide" { try await analyzeProject(url) } else { try await analyzeMovie(url) }
    default:
        fail(usage)
    }
} catch {
    fail("error: \(error)")
}

// MARK: - Analysis

func analyzeMovie(_ url: URL) async throws {
    // Rendered exports: look only at the middle of the frame (the content area).
    let flashes = SyncAnalysis.flashTimes(try await SyncAnalysis.lumaSeries(url: url, region: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)))
    let beeps = SyncAnalysis.toneOnsets(try await SyncAnalysis.audioSamples(url: url))
    print("flashes: \(fmt(flashes))")
    print("beeps:   \(fmt(beeps))")
    if let o = SyncAnalysis.offset(reference: flashes, beeps) { print("audio vs video: \(o)  (+ = audio late)") }
}

func analyzeProject(_ url: URL) async throws {
    let project = try GlideProject.load(from: url)
    let m = project.manifest
    print("Screen: measuring flashes…")
    let flashes = SyncAnalysis.flashTimes(try await SyncAnalysis.lumaSeries(url: project.screenURL))
    print("  \(flashes.count) flashes: \(fmt(flashes.prefix(8).map { $0 }))\(flashes.count > 8 ? " …" : "")")
    for t in m.audioTracks {
        let beeps = SyncAnalysis.toneOnsets(try await SyncAnalysis.audioSamples(url: project.fileURL(t))).map { $0 + t.startTime }
        print("\(t.deviceName ?? t.kind) [\(t.kind)]: \(beeps.count) beeps")
        if let o = SyncAnalysis.offset(reference: flashes, beeps) {
            print("  vs screen: \(o)  (+ = audio late)")
        } else {
            print("  no beeps matched the flashes")
        }
    }
    if let cam = m.webcam {
        let series = try await SyncAnalysis.lumaSeries(url: project.fileURL(cam)).map { (t: $0.t + cam.startTime, luma: $0.luma) }
        let camFlashes = SyncAnalysis.flashTimes(series)
        print("Webcam (\(cam.deviceName ?? "camera")): \(camFlashes.count) brightness jumps (screen light on you/the room)")
        if let o = SyncAnalysis.offset(reference: flashes, camFlashes) {
            print("  vs screen: \(o)  (+ = webcam late; resolution ≈ one camera frame)")
        } else {
            print("  no jumps matched the flashes (face the screen, or dim the room)")
        }
    }
}

// MARK: - Test video

func makeTestVideo(url: URL, duration: Double) async throws {
    let W = 1920, H = 1080, fps = 60
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W,
        kCVPixelBufferHeightKey as String: H,
    ])
    let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
    ])
    vIn.expectsMediaDataInRealTime = false
    aIn.expectsMediaDataInRealTime = false
    writer.add(vIn); writer.add(aIn)
    guard writer.startWriting() else { throw writer.error ?? GlideError.message("Cannot write") }
    writer.startSession(atSourceTime: .zero)

    let frames = Int(duration * Double(fps))
    func flashing(_ f: Int) -> Bool { f >= fps && f % fps < 3 } // 3 frames (50 ms) at every whole second
    // Audio: 1 kHz, 50 ms, at every whole second from 1 s.
    let rate = 48_000
    let total = Int(duration * Double(rate))
    var pcm = [Float](repeating: 0, count: total * 2)
    for i in 0..<total {
        let t = Double(i) / Double(rate)
        let k = Int(t.rounded(.down))
        let v: Float = k >= 1 && t - Double(k) < 0.05 ? Float(0.7 * sin(2 * .pi * 1000 * (t - Double(k)))) : 0
        pcm[2 * i] = v; pcm[2 * i + 1] = v
    }
    var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
                                           mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                           mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
                                           mBitsPerChannel: 32, mReserved: 0)
    var afd: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &afd)
    func audioBuffer(from start: Int, count: Int) -> CMSampleBuffer? {
        var bb: CMBlockBuffer?
        let bytes = count * 8
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &bb)
        guard let bb else { return nil }
        pcm.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress! + start * 8, blockBuffer: bb, offsetIntoDestination: 0, dataLength: bytes)
        }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb, formatDescription: afd!,
                                                             sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)),
                                                             packetDescriptions: nil, sampleBufferOut: &sb)
        return sb
    }

    var f = 0, a = 0
    let chunk = 4800
    while f < frames || a < total {
        var progressed = false
        if f < frames && vIn.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool {
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
            if let pb = pbOut {
                CVPixelBufferLockBaseAddress(pb, [])
                let v: UInt8 = flashing(f) ? 255 : 0
                memset(CVPixelBufferGetBaseAddress(pb), Int32(v), CVPixelBufferGetBytesPerRow(pb) * H)
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
                f += 1
                progressed = true
                if f == frames { vIn.markAsFinished() }
            }
        }
        if a < total && aIn.isReadyForMoreMediaData {
            let n = min(chunk, total - a)
            if let sb = audioBuffer(from: a, count: n) { aIn.append(sb) }
            a += n
            progressed = true
            if a == total { aIn.markAsFinished() }
        }
        if !progressed { usleep(1000) }
    }
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error ?? GlideError.message("Writing the test video failed") }
}
