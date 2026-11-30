import GlideCore
import SwiftUI

/// Side-panel tab: generate captions from the recording's speech, style them, list them.
struct CaptionsTab: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("captionLanguage") private var language = Transcriber.defaultLanguage
    @AppStorage("captionSource") private var source = "mic"

    private static let languages = Transcriber.languages()

    var body: some View {
        if model.captionSources.isEmpty {
            EmptyTabNote(icon: "captions.bubble",
                         text: "This recording has no audio to caption. Turn on the microphone in the recording bar before recording.")
        } else if let t = model.project?.transcript {
            styleCard
            CaptionList(transcript: t)
                // A new transcript (regenerated) rebuilds the list, dropping any half-typed text.
                .id(model.transcriptRevision)
            Card("Regenerate") {
                sourceRow
                if model.captionTask != nil {
                    progress
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text("Regenerating transcribes the audio again and replaces every line, including any text you've fixed.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.yellow.opacity(0.22), lineWidth: 1))
                    Button { generate() } label: { Label("Regenerate captions", systemImage: "arrow.clockwise") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary))
                        .frame(maxWidth: .infinity)
                }
                if let e = model.captionError { errorText(e) }
            }
        } else {
            generateCard
        }
    }

    private var effectiveSource: String {
        model.captionSources.contains { $0.kind == source } ? source : model.captionSources[0].kind
    }

    private func generate() {
        model.generateCaptions(from: effectiveSource, language: language)
    }

    private var generateCard: some View {
        Card("Captions") {
            Hint("Turn what you say into captions on the video, and a captions file with each export.")
            sourceRow
            SettingPicker("Language", selection: $language) {
                ForEach(Self.languages, id: \.identifier) { Text(Transcriber.name($0)).tag($0.identifier) }
            }
            if model.captionTask != nil {
                progress
            } else {
                Button { generate() } label: { Label("Generate captions", systemImage: "captions.bubble") }
                    .buttonStyle(GlideButtonStyle(kind: .primary))
                    .frame(maxWidth: .infinity)
            }
            if let e = model.captionError { errorText(e) }
        }
        .disabled(model.project == nil)
    }

    /// Which recorded audio to transcribe, when there are both.
    @ViewBuilder private var sourceRow: some View {
        if model.captionSources.count > 1 {
            SettingRow("From") {
                HStack(spacing: 6) {
                    Chip(title: "Microphone", selected: effectiveSource == "mic") { source = "mic" }
                    Chip(title: "System audio", selected: effectiveSource == "system") { source = "system" }
                }
                .frame(width: 190)
            }
            .disabled(model.captionTask != nil)
        }
    }

    private var progress: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Transcribing…").font(.system(size: 12.5)).foregroundStyle(Theme.textMuted)
            Spacer()
            Button("Cancel") { model.cancelCaptions() }
                .buttonStyle(GlideButtonStyle(kind: .ghost, size: .small))
        }
    }

    private func errorText(_ e: String) -> some View {
        Text(e)
            .font(.system(size: 11.5))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var styleCard: some View {
        Card("Captions") {
            Toggle("Show on video", isOn: $model.settings.showCaptions)
            Group {
                SettingRow("Position") {
                    HStack(spacing: 6) {
                        Chip(title: "Bottom", selected: model.settings.captionPosition == "bottom") { model.settings.captionPosition = "bottom" }
                        Chip(title: "Top", selected: model.settings.captionPosition == "top") { model.settings.captionPosition = "top" }
                    }
                    .frame(width: 170)
                }
                SettingRow("Style") {
                    HStack(spacing: 6) {
                        Chip(title: "Dark", selected: model.settings.captionStyle == "dark") { model.settings.captionStyle = "dark" }
                        Chip(title: "Light", selected: model.settings.captionStyle == "light") { model.settings.captionStyle = "light" }
                    }
                    .frame(width: 170)
                }
                Toggle("Dim upcoming words", isOn: $model.settings.captionHighlight)
                    .help("Words light up as they are said")
                SettingSlider(title: "Size", value: $model.settings.captionSize, range: 0.6...1.8, format: "%.0f%%", scale: 100)
            }
            .disabled(!model.settings.showCaptions)
            Toggle("Save .srt file with exports", isOn: $model.settings.captionsFile)
                .help("Writes a captions file next to the exported video, for YouTube, Vimeo and video players")
        }
    }
}

private extension Captions.Cue {
    /// Row identity: a line whose text changes gets a fresh row (and text field).
    var listID: String { "\(wordRange.lowerBound)|\(text)" }
}

/// The captions in order: click a time to jump there, click the text to edit it.
private struct CaptionList: View {
    @EnvironmentObject var model: AppModel
    let transcript: Transcript

    var body: some View {
        let speed = model.edits.playbackSpeed
        let range = model.edits.range(duration: model.project?.manifest.duration ?? 0)
        let cues = Captions.cues(words: transcript.words, speed: speed).filter { $0.end > range.start && $0.start < range.end }
        Card("Lines") {
            if cues.isEmpty {
                Hint("No speech inside the trimmed clip.")
            } else {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(cues, id: \.listID) { c in
                        CueRow(time: max(c.start - range.start, 0) / speed, text: c.text,
                               seek: { model.preview.seek(to: max(c.start, range.start) + 0.01) },
                               commit: { model.editCaption(words: c.wordRange, original: c.text, text: $0) })
                    }
                }
                .padding(.horizontal, -6)
                Hint("Click a line to fix its text. Clear a line to remove it.")
            }
        }
    }
}

private struct CueRow: View {
    @EnvironmentObject var model: AppModel
    let time: Double
    let text: String
    let seek: () -> Void
    let commit: (String) -> Void
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: seek) {
                Text(String(format: "%d:%02d", Int(time) / 60, Int(time) % 60))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(hovering ? Theme.accent : Theme.textMuted)
                    .frame(width: 32, alignment: .leading)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .pointerCursor()
            .help("Jump here")
            TextField("Caption", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...4)
                .focused($focused)
                .onSubmit { focused = false }
        }
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(focused ? Theme.canvas : hovering ? Theme.hover : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Theme.accent : .clear))
        .hoverState($hovering)
        .onAppear { draft = text }
        .onChange(of: focused) { _, f in
            model.editingText = f
            if f {
                seek()
            } else {
                let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if new != text { commit(new) } else { draft = text }
            }
        }
        .onExitCommand { draft = text; focused = false }
        .onDisappear { if focused { model.editingText = false } }
    }
}
