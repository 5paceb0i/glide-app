import AVFoundation
import XCTest
@testable import GlideCore

final class AudioTrackWriterTests: XCTestCase {
    func tmp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("glide-test-\(UUID().uuidString)-\(name).caf")
    }

    /// A constant-valued buffer.
    func buffer(rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount, value: Float) -> AVAudioPCMBuffer {
        let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: frames)!
        b.frameLength = frames
        for c in 0..<Int(channels) { b.floatChannelData![c].update(repeating: value, count: Int(frames)) }
        return b
    }

    func read(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: b)
        XCTAssertEqual(f.processingFormat.channelCount, 2)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![1], count: Int(b.frameLength))) // right channel
    }

    func testBuffersArePlacedByTimestamp() throws {
        let url = tmp("place")
        let w = try AudioTrackWriter(url: url, anchorHostTime: 100)
        // 10 ms buffers; starts 0.5 s late, has a 200 ms gap, and one buffer overlapping by 20 ms.
        for k in 0..<100 where !(30..<50).contains(k) {
            w.append(buffer(rate: 48000, channels: 2, frames: 480, value: Float(k + 1) / 200), hostTime: 100.5 + Double(k) * 0.01)
        }
        w.append(buffer(rate: 48000, channels: 2, frames: 480, value: 0.9), hostTime: 100.5 + 0.98) // overlaps buffer 98–99
        XCTAssertTrue(w.finish())
        let s = try read(url)
        XCTAssertEqual(s.count, 24000 + 100 * 480)
        XCTAssertEqual(s[23_999], 0)
        XCTAssertEqual(s[24_000 + 240], 1.0 / 200, accuracy: 1e-4)        // buffer 0
        XCTAssertEqual(s[24_000 + 40 * 480], 0)                           // inside the gap
        XCTAssertEqual(s[24_000 + 50 * 480 + 10], 51.0 / 200, accuracy: 1e-4) // buffer 50 right where it belongs
        XCTAssertEqual(s[24_000 + 99 * 480 + 10], 100.0 / 200, accuracy: 1e-4) // overlapping buffer was trimmed away
    }

    func testMonoAt44kIsResampledToStereo48k() throws {
        let url = tmp("mono")
        let w = try AudioTrackWriter(url: url, anchorHostTime: 0)
        for k in 0..<100 { w.append(buffer(rate: 44100, channels: 1, frames: 441, value: 0.5), hostTime: Double(k) * 0.01) }
        XCTAssertTrue(w.finish())
        let s = try read(url)
        XCTAssertEqual(Double(s.count), 48000, accuracy: 480) // 1 s
        XCTAssertEqual(s[24_000], 0.5, accuracy: 1e-3)        // mono → right channel too
    }

    func testEmptyTrackIsDeleted() throws {
        let url = tmp("empty")
        let w = try AudioTrackWriter(url: url, anchorHostTime: 0)
        XCTAssertFalse(w.finish())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
