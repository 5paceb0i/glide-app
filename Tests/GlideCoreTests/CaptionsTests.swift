import XCTest
@testable import GlideCore

final class CaptionsTests: XCTestCase {
    private func words(_ s: String, start: Double = 0, step: Double = 0.3) -> [Transcript.Word] {
        s.split(separator: " ").enumerated().map { i, w in
            Transcript.Word(text: String(w), start: start + Double(i) * step, end: start + Double(i) * step + 0.25)
        }
    }

    func testBreaksAtSentencesPausesAndLength() {
        // Sentence end.
        var c = Captions.cues(words: words("Hello there. This is Glide"))
        XCTAssertEqual(c.map(\.text), ["Hello there.", "This is Glide"])
        // Pause.
        c = Captions.cues(words: words("one two") + words("three four", start: 3))
        XCTAssertEqual(c.map(\.text), ["one two", "three four"])
        // Length: no cue over maxChars.
        c = Captions.cues(words: words(Array(repeating: "word", count: 40).joined(separator: " ")))
        XCTAssertTrue(c.allSatisfy { $0.text.count <= Captions.maxChars })
        XCTAssertGreaterThan(c.count, 1)
    }

    func testCueTimesHoldAndDontOverlap() {
        let c = Captions.cues(words: words("one two") + words("three four", start: 3))
        XCTAssertEqual(c[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(c[0].end, 0.55 + Captions.hold, accuracy: 1e-9) // last word ends 0.55
        for (a, b) in zip(c, c.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
        // Speed: holds are output seconds.
        let fast = Captions.cues(words: words("one two") + words("three four", start: 3), speed: 2)
        XCTAssertEqual(fast[0].end, 0.55 + Captions.hold * 2, accuracy: 1e-9)
    }

    func testStateWordAndFade() {
        let c = Captions.cues(words: words("one two three"))
        XCTAssertNil(Captions.state(at: -0.1, cues: c, speed: 1))
        let s = Captions.state(at: 0.35, cues: c, speed: 1)!
        XCTAssertEqual(s.index, 0)
        XCTAssertEqual(s.word, 1)
        XCTAssertEqual(s.alpha, 1, accuracy: 1e-9)
        XCTAssertEqual(Captions.state(at: 0.05, cues: c, speed: 1)!.alpha, 0.5, accuracy: 1e-9)
        XCTAssertNil(Captions.state(at: c[0].end + 0.01, cues: c, speed: 1))
    }

    func testSRTInOutputTime() {
        let c = Captions.cues(words: words("Hello there.") + words("Second line", start: 10), speed: 2)
        // Trim starts at 1 s, 2× speed: the first cue is cut at the trim start, then output times halve.
        let srt = Captions.srt(cues: c, start: 1, end: 20, speed: 2)
        XCTAssertEqual(srt, "1\n00:00:00,000 --> 00:00:00,375\nHello there.\n\n2\n00:00:04,500 --> 00:00:05,375\nSecond line\n\n")
        // A cue entirely before the trim is left out.
        XCTAssertFalse(Captions.srt(cues: c, start: 2, end: 20, speed: 2).contains("Hello"))
        XCTAssertEqual(Captions.srtTime(3725.5), "01:02:05,500")
    }

    func testTranscriptRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".glide")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var p = GlideProject(url: dir, manifest: Manifest(displayID: 1, displayX: 0, displayY: 0, displayWidth: 100, displayHeight: 100,
                                                          scaleFactor: 1, videoWidth: 100, videoHeight: 100, startHostTime: 0, duration: 5),
                             events: EventLog())
        p.transcript = Transcript(locale: "en-US", source: "mic", words: words("hi there"))
        try p.saveTranscript()
        XCTAssertEqual(GlideProject.loadTranscript(from: dir), p.transcript)
        p.transcript = nil
        try p.saveTranscript()
        XCTAssertNil(GlideProject.loadTranscript(from: dir))
    }
}

final class CaptionEditTests: XCTestCase {
    private let t = Transcript(locale: "en-US", source: "mic", words: [
        .init(text: "Hello", start: 0, end: 0.4), .init(text: "wrld.", start: 0.5, end: 1.0),
        .init(text: "Next", start: 3, end: 3.3), .init(text: "line", start: 3.4, end: 3.8),
    ])

    func testCueWordRanges() {
        let c = Captions.cues(words: t.words)
        XCTAssertEqual(c.map(\.wordRange), [0..<2, 2..<4])
    }

    func testSameCountKeepsTimes() {
        let e = t.replacingWords(in: 0..<2, with: "Hello world.")
        XCTAssertEqual(e.words.map(\.text), ["Hello", "world.", "Next", "line"])
        XCTAssertEqual(e.words[1].start, 0.5)
        XCTAssertEqual(e.words[1].end, 1.0)
    }

    func testDifferentCountSpreadsOverSpan() {
        let e = t.replacingWords(in: 0..<2, with: "  Hi there my friend. ")
        XCTAssertEqual(e.words.count, 6)
        XCTAssertEqual(e.words[0].start, 0)
        XCTAssertEqual(e.words[3].end, 1.0, accuracy: 1e-9)
        for (a, b) in zip(e.words[0..<4], e.words[1..<4]) { XCTAssertEqual(a.end, b.start, accuracy: 1e-9) }
        XCTAssertEqual(e.words[4].text, "Next")
    }

    func testEmptyDeletes() {
        let e = t.replacingWords(in: 2..<4, with: "  ")
        XCTAssertEqual(e.words.map(\.text), ["Hello", "wrld."])
    }
}

final class AudioLevelTests: XCTestCase {
    func testLimiterAndLevelGain() {
        XCTAssertEqual(AudioGain.limit(0.5), 0.5)
        XCTAssertLessThanOrEqual(AudioGain.limit(3), 1); XCTAssertLessThan(AudioGain.limit(1), 1)
        XCTAssertGreaterThanOrEqual(AudioGain.limit(-3), -1)
        XCTAssertEqual(Transcriber.levelGain(rmsOfActiveWindows: [0.02, 0.02, 0.0001]), 5, accuracy: 1e-5) // quiet speech raised
        XCTAssertEqual(Transcriber.levelGain(rmsOfActiveWindows: [0.3]), 1)    // loud: unchanged
        XCTAssertEqual(Transcriber.levelGain(rmsOfActiveWindows: [0.004]), Transcriber.maxGain)
        XCTAssertEqual(Transcriber.levelGain(rmsOfActiveWindows: []), 1)
    }
}

final class AudioLevelGainTests: XCTestCase {
    func testLevelGain() {
        // Quiet speech (−34 dBFS) is raised to the target, loud audio lowered, silence untouched.
        XCTAssertEqual(AudioLevel.gain(rms: [0.02, 0.02, 0.0001], target: AudioLevel.speechTarget), AudioLevel.speechTarget / 0.02, accuracy: 1e-5)
        XCTAssertEqual(AudioLevel.gain(rms: [0.5], target: AudioLevel.speechTarget), AudioLevel.gainRange.lowerBound)
        XCTAssertEqual(AudioLevel.gain(rms: [0.001], target: AudioLevel.speechTarget), 1)
        XCTAssertEqual(AudioLevel.gain(rms: [0.004], target: AudioLevel.speechTarget), AudioLevel.gainRange.upperBound)
    }
}
