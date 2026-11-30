import GlideCore
import SwiftUI

extension AppModel {
    /// The audio tracks captions can be made from: the microphone first, then system audio.
    var captionSources: [MediaTrack] {
        let tracks = project?.manifest.audioTracks ?? []
        return ["mic", "system"].compactMap { k in tracks.first { $0.kind == k } }
    }

    /// Transcribes `kind` ("mic" | "system") of the open project in `language` and shows the captions.
    func generateCaptions(from kind: String, language: String) {
        guard let project, captionTask == nil, let track = project.manifest.audioTrack(kind) else { return }
        captionError = nil
        let manifest = project.manifest
        captionTask = Task { [weak self] in
            do {
                let transcript = try await Transcriber.transcribe(project: project, track: track, language: language)
                guard let self else { return }
                self.captionTask = nil
                // The same recording may have been renamed meanwhile; it may also have been closed.
                guard var p = self.project, p.manifest == manifest else { return }
                if transcript.words.isEmpty {
                    self.captionError = "No speech found in the \(kind == "mic" ? "microphone" : "system audio") track."
                    return
                }
                p.transcript = transcript
                try? p.saveTranscript()
                self.project = p
                self.transcriptRevision += 1
                self.preview.setTranscript(transcript)
            } catch is CancellationError {
                // cancelCaptions() already cleared the task (a new one may be running).
            } catch {
                self?.captionTask = nil
                self?.captionError = Self.describe(error)
            }
        }
    }

    func cancelCaptions() {
        captionTask?.cancel()
        captionTask = nil
    }

    /// Replaces the words of one caption line, which read `original`, with `text` (empty removes
    /// the line). Ignored if the line changed meanwhile (e.g. the captions were regenerated).
    func editCaption(words range: Range<Int>, original: String, text: String) {
        guard var p = project, let t = p.transcript, range.upperBound <= t.words.count,
              t.words[range].map(\.text).joined(separator: " ") == original else { return }
        let new = t.replacingWords(in: range, with: text)
        guard new != t else { return }
        p.transcript = new
        try? p.saveTranscript()
        project = p
        preview.setTranscript(new)
    }

    func removeCaptions() {
        guard var p = project else { return }
        p.transcript = nil
        try? p.saveTranscript()
        project = p
        transcriptRevision += 1
        preview.setTranscript(nil)
    }
}
