import AppKit
import CryptoKit
import GlideCore
import UniformTypeIdentifiers

extension AppModel {
    enum ExportDestination {
        case file(URL)
        case clipboard
    }

    private var projectName: String {
        project?.url.deletingPathExtension().lastPathComponent ?? "Glide"
    }

    /// Identifies an export's inputs: same fingerprint → same video.
    private func fingerprint(_ project: GlideProject, _ settings: RenderSettings) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        var h = SHA256()
        h.update(data: Data(project.url.standardizedFileURL.path.utf8))
        h.update(data: (try? enc.encode(settings)) ?? Data())
        h.update(data: (try? enc.encode(project.edits)) ?? Data())
        h.update(data: (try? enc.encode(project.manifest)) ?? Data())
        h.update(data: (try? enc.encode(project.transcript)) ?? Data())
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func chooseExportFile() {
        guard project != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        panel.nameFieldStringValue = projectName + ".mp4"
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(to: .file(url))
    }

    func export(to destination: ExportDestination) {
        guard let project, !isBusy else { return }
        if case .rendering = phase { return }
        preview.pause()
        let settings = self.settings
        let fp = fingerprint(project, settings)

        let target: URL
        switch destination {
        case .file(let url):
            target = url
        case .clipboard:
            // Nothing changed since the last export → reuse that file.
            if let last = lastExport, last.fingerprint == fp, FileManager.default.fileExists(atPath: last.url.path) {
                copyToPasteboard(last.url)
                lastRenderSummary = "Copied \(last.url.lastPathComponent) to the clipboard (unchanged since the last export)."
                exportResult = ExportResult(url: last.url, toClipboard: true)
                phase = .ready
                return
            }
            let dir = project.url.appendingPathComponent("exports", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            target = dir.appendingPathComponent(projectName + ".mp4")
        }

        exportResult = nil
        phase = .rendering(0)
        renderTask = Task.detached(priority: .userInitiated) { [self] in
            do {
                try settings.encoded().write(to: project.settingsURL, options: .atomic)
                // Render next to the target, then swap in, so a cancelled export never leaves a broken file.
                let temp = target.deletingLastPathComponent()
                    .appendingPathComponent(".\(UUID().uuidString).\(target.pathExtension.isEmpty ? "mp4" : target.pathExtension)")
                let stats = try await Exporter.export(project: project, settings: settings, to: temp, progress: { p in
                    Task { @MainActor in
                        if case .rendering = self.phase { self.phase = .rendering(p) }
                    }
                }, isCancelled: { Task.isCancelled })
                _ = try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: temp, to: target)
                if case .file = destination, settings.captionsFile, let t = project.transcript, !t.words.isEmpty {
                    // Captions file next to the video, for YouTube, Vimeo and players.
                    let r = project.edits.range(duration: project.manifest.duration, fps: settings.fps)
                    let speed = project.edits.playbackSpeed
                    let srt = Captions.srt(cues: Captions.cues(words: t.words, speed: speed), start: r.start, end: r.end, speed: speed)
                    try? srt.write(to: target.deletingPathExtension().appendingPathExtension("srt"), atomically: true, encoding: .utf8)
                }
                await MainActor.run {
                    self.lastExport = (fp, target)
                    self.outputURL = target
                    let info = String(format: "%.1fs, rendered in %.1fs", stats.duration, stats.wallSeconds)
                    if case .clipboard = destination {
                        self.copyToPasteboard(target)
                        self.lastRenderSummary = "Copied \(target.lastPathComponent) to the clipboard (\(info)). Paste it anywhere."
                    } else {
                        self.lastRenderSummary = "Exported \(target.lastPathComponent) (\(info))."
                    }
                    if case .clipboard = destination {
                        self.exportResult = ExportResult(url: target, toClipboard: true)
                    } else {
                        self.exportResult = ExportResult(url: target, toClipboard: false)
                    }
                    self.phase = .ready
                }
            } catch is CancellationError {
            } catch {
                await MainActor.run { self.phase = .failed("Export failed: \(error)") }
            }
        }
    }

    func cancelExport() {
        renderTask?.cancel()
        renderTask = nil
        if case .rendering = phase { phase = .idle }
    }

    /// Puts the video file on the pasteboard the way Finder's Copy does, so it pastes as a file
    /// into Slack, Messages, Mail, Finder, browsers, etc.
    func copyToPasteboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        // Legacy type some apps still look for.
        let legacy = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        pb.addTypes([legacy], owner: nil)
        pb.setPropertyList([url.path], forType: legacy)
    }
}
