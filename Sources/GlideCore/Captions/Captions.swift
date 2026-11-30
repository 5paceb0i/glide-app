import Foundation

/// Spoken words of a recording with their times, from speech recognition. Stored as
/// `transcript.json`; absent = no captions.
public struct Transcript: Codable, Equatable {
    public var version = 1
    /// Language identifier, e.g. "en-US".
    public var locale: String
    /// The audio track transcribed: "mic" | "system".
    public var source: String
    public var words: [Word]

    public struct Word: Codable, Equatable {
        public var text: String
        /// Recording seconds.
        public var start: Double
        public var end: Double
        public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
    }

    public init(locale: String, source: String, words: [Word]) {
        self.locale = locale; self.source = source; self.words = words
    }

    /// Replaces `words[range]` with the words of `text`, spread over the same time span: with
    /// the same number of words each keeps its time (a corrected spelling); otherwise each new word
    /// gets a share of the span by its length. Empty `text` deletes the words.
    public func replacingWords(in range: Range<Int>, with text: String) -> Transcript {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count else { return self }
        let new = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let old = Array(words[range])
        var out: [Word]
        if new.count == old.count {
            out = zip(old, new).map { Word(text: $1, start: $0.start, end: $0.end) }
        } else {
            let a = old[0].start, b = max(old[old.count - 1].end, a)
            let weights = new.map { Double($0.count + 1) }
            let total = max(weights.reduce(0, +), 1)
            var t = a
            out = []
            for (w, wt) in zip(new, weights) {
                let d = (b - a) * wt / total
                out.append(Word(text: w, start: t, end: t + d))
                t += d
            }
        }
        var copy = self
        copy.words.replaceSubrange(range, with: out)
        return copy
    }
}

extension GlideProject {
    public var transcriptURL: URL { url.appendingPathComponent("transcript.json") }

    public static func loadTranscript(from url: URL) -> Transcript? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("transcript.json")) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    /// Writes `transcript` (nil deletes the file).
    public func saveTranscript() throws {
        guard let transcript else {
            try? FileManager.default.removeItem(at: transcriptURL)
            return
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(transcript).write(to: transcriptURL, options: .atomic)
    }
}

/// Groups transcript words into caption cues and times them on screen.
public enum Captions {
    /// One caption on screen: a short phrase.
    public struct Cue: Equatable {
        /// Recording seconds: shown from `start` until `end`.
        public var start: Double
        public var end: Double
        public var words: [Transcript.Word]
        /// Where `words` are in the transcript's words (for editing).
        public var wordRange: Range<Int>
        public var text: String { words.map(\.text).joined(separator: " ") }
    }

    /// A cue ends before a word that would make it longer than this many characters…
    public static let maxChars = 42
    /// …or longer than this (output seconds), after a pause this long, or after a sentence ends.
    public static let maxDuration = 5.0
    public static let pauseBreak = 0.7
    /// Output seconds a cue stays after its last word (unless the next one starts), and the least
    /// time a cue is shown.
    public static let hold = 0.6
    public static let minDuration = 0.8
    public static let fade = 0.1

    public static func cues(words: [Transcript.Word], speed: Double = 1) -> [Cue] {
        var groups: [(words: [Transcript.Word], range: Range<Int>)] = []
        var cur: [Transcript.Word] = []
        var curStart = 0
        var chars = 0
        for (i, w) in words.enumerated() {
            let text = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let word = Transcript.Word(text: text, start: w.start, end: max(w.end, w.start))
            if let last = cur.last, let first = cur.first {
                let sentenceEnd = last.text.last.map { ".?!…".contains($0) } ?? false
                if (word.start - last.end) / speed > pauseBreak || chars + 1 + text.count > maxChars
                    || (word.end - first.start) / speed > maxDuration || sentenceEnd {
                    groups.append((cur, curStart..<i))
                    cur = []
                    chars = 0
                }
            }
            if cur.isEmpty { curStart = i }
            chars += (cur.isEmpty ? 0 : 1) + text.count
            cur.append(word)
        }
        if !cur.isEmpty { groups.append((cur, curStart..<words.count)) }

        var out: [Cue] = []
        for (i, (g, range)) in groups.enumerated() {
            let start = g[0].start
            let next = i + 1 < groups.count ? groups[i + 1].words[0].start : Double.infinity
            var end = max(g[g.count - 1].end + hold * speed, start + minDuration * speed)
            end = min(end, next)
            out.append(Cue(start: start, end: max(end, start + 0.01), words: g, wordRange: range))
        }
        return out
    }

    /// The cue shown at recording time `t`: its index, the word being spoken (the last one that
    /// has started) and its opacity. Cues that follow each other closely don't fade in between.
    public static func state(at t: Double, cues: [Cue], speed: Double) -> (index: Int, word: Int, alpha: Double)? {
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard found >= 0, t < cues[found].end else { return nil }
        let c = cues[found]
        let joinedBefore = found > 0 && (c.start - cues[found - 1].end) / speed < 0.15
        let joinedAfter = found + 1 < cues.count && (cues[found + 1].start - c.end) / speed < 0.15
        let fin = joinedBefore ? 1 : min((t - c.start) / speed / fade, 1)
        let fout = joinedAfter ? 1 : min((c.end - t) / speed / fade, 1)
        let word = c.words.lastIndex { $0.start <= t } ?? 0
        return (found, word, max(0, min(fin, fout)))
    }

    /// SubRip (.srt) captions for the exported video: cues inside the output range `start…end`
    /// (recording seconds), timed in output seconds at `speed`.
    public static func srt(cues: [Cue], start: Double, end: Double, speed: Double) -> String {
        var out = ""
        var n = 0
        for c in cues where c.end > start && c.start < end {
            let a = (max(c.start, start) - start) / speed, b = (min(c.end, end) - start) / speed
            guard b - a >= 0.001 else { continue }
            n += 1
            out += "\(n)\n\(srtTime(a)) --> \(srtTime(b))\n\(c.text)\n\n"
        }
        return out
    }

    static func srtTime(_ s: Double) -> String {
        let ms = Int((max(s, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
