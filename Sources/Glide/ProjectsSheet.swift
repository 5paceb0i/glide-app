import AppKit
import AVFoundation
import SwiftUI

/// Open a project: a grid of the projects in ~/Movies/Glide and recently opened ones, each with a
/// thumbnail from its recording, name, date and length. Browse… opens one from anywhere else.
struct ProjectsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [RecentProjects.Entry] = RecentProjects.list(500)
    @State private var query = ""

    private var shown: [RecentProjects.Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.accentSoft))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Projects").font(.system(size: 15, weight: .medium))
                    Text(entries.count == 1 ? "1 project" : "\(entries.count) projects")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textMuted)
                }
                Spacer()
                SearchField(text: $query)
            }

            Group {
                if entries.isEmpty {
                    note("No projects yet. Make a recording, or browse for a .glide project.")
                } else if shown.isEmpty {
                    note("No project names match “\(query)”.")
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: 3),
                                  spacing: 4) {
                            ForEach(shown) { e in
                                ProjectCard(entry: e, isOpen: model.project?.url.standardizedFileURL == e.url.standardizedFileURL) {
                                    open(e.url)
                                }
                                .contextMenu {
                                    Button("Open") { open(e.url) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.automatic)
                }
            }
            .frame(height: 440)

            VStack(spacing: 12) {
                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.horizontal, -22)
                HStack(spacing: 8) {
                    Button {
                        dismiss()
                        // Let the sheet close before the open panel appears.
                        DispatchQueue.main.async { model.browseForProject() }
                    } label: { Label("Browse…", systemImage: "folder") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .help("Open a .glide project from another folder")
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding([.horizontal, .top], 22)
        .padding(.bottom, 12)
        .frame(width: 760)
        .background(Theme.surface)
        .focusEffectDisabled()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ url: URL) {
        dismiss()
        if model.project?.url.standardizedFileURL != url.standardizedFileURL { model.openProject(at: url) }
    }
}

private struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textMuted)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 200, height: 28)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.hover))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border))
    }
}

private struct ProjectCard: View {
    let entry: RecentProjects.Entry
    let isOpen: Bool
    let action: () -> Void
    @State private var thumb: ProjectThumbnails.Thumb?
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35))
                    if let img = thumb?.image {
                        Image(nsImage: img)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(img.size.width / max(img.size.height, 1) > 1.6 ? 0 : 6)
                            .transition(.opacity)
                    } else if thumb != nil {
                        Image(systemName: "film").font(.system(size: 22)).foregroundStyle(Theme.textMuted)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isOpen ? Theme.accent : hovering ? Theme.accent.opacity(0.55) : Theme.border,
                                  lineWidth: isOpen ? 2 : 1))
                .overlay(alignment: .bottomTrailing) {
                    if let d = thumb?.duration {
                        Text(timecodeShort(d.rounded()))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(.black.opacity(0.6)))
                            .padding(7)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isOpen {
                        Text("Open")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.accent))
                            .padding(7)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(RecentProjects.describe(entry.date))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textMuted)
                }
                .padding(.horizontal, 2)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 13).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .animation(Theme.hoverAnimation, value: hovering)
        .help(entry.url.path)
        .task(id: entry.url) {
            let t = await ProjectThumbnails.shared.thumb(for: entry.url)
            withAnimation(.easeOut(duration: 0.2)) { thumb = t }
        }
    }
}

/// Thumbnails (a frame of the raw recording) and lengths of projects, made in the background and
/// kept for the session (keyed by path and the recording's modification date).
actor ProjectThumbnails {
    static let shared = ProjectThumbnails()

    struct Thumb: @unchecked Sendable {
        var image: NSImage?
        var duration: Double?
    }

    private var cache: [String: Thumb] = [:]

    func thumb(for url: URL) async -> Thumb {
        let screen = url.appendingPathComponent("screen.mov")
        let mtime = (try? screen.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.standardizedFileURL.path)|\(mtime)"
        if let t = cache[key] { return t }
        let duration = Self.duration(url)
        var image: NSImage?
        if FileManager.default.fileExists(atPath: screen.path) {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: screen))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 560, height: 560)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            // A moment in, past the first frame (often the app switching to what's recorded).
            let at = min(1.5, max((duration ?? 2) / 3, 0))
            if let cg = try? await gen.image(at: CMTime(seconds: at, preferredTimescale: 600)).image {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        let t = Thumb(image: image, duration: duration)
        cache[key] = t
        return t
    }

    /// Recording length from the manifest (without loading the event log).
    private static func duration(_ url: URL) -> Double? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("manifest.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["duration"] as? Double
    }
}
