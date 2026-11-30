import AppKit
import SwiftUI

/// Projects opened recently, newest first. Stored as paths + dates in user defaults; projects
/// in ~/Movies/Glide that were never opened here fall back to their modification date.
enum RecentProjects {
    /// The app icon from the bundle's asset catalog. `NSApp.applicationIconImage` goes through the
    /// icon cache, which can still hold a generic icon for a freshly built app.
    static var appIcon: NSImage {
        if let i = NSImage(named: "AppIcon") { return i }
        if let u = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let i = NSImage(contentsOf: u) { return i }
        return NSApp.applicationIconImage
    }

    struct Entry: Identifiable, Hashable {
        let url: URL
        let date: Date
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    private static let key = "recentProjects"
    private static let limit = 20

    static func noteOpened(_ url: URL) {
        var stored = load().filter { $0.0 != url.standardizedFileURL.path }
        stored.insert((url.standardizedFileURL.path, Date()), at: 0)
        save(Array(stored.prefix(limit)))
    }

    /// Keeps a renamed project's place in the list.
    static func noteMoved(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path
        save(load().map { $0.0 == oldPath ? (new.standardizedFileURL.path, $0.1) : $0 })
    }

    /// Drops a deleted project from the list.
    static func forget(_ url: URL) {
        let path = url.standardizedFileURL.path
        save(load().filter { $0.0 != path })
    }

    /// The most recent `count` projects that still exist on disk.
    static func list(_ count: Int) -> [Entry] {
        let fm = FileManager.default
        var byPath: [String: Date] = [:]
        for (path, date) in load() where fm.fileExists(atPath: path) { byPath[path] = date }
        let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Glide")
        if let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                   options: .skipsHiddenFiles) {
            for u in items where u.pathExtension == "glide" {
                let path = u.standardizedFileURL.path
                guard byPath[path] == nil else { continue }
                byPath[path] = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
        }
        return byPath.map { Entry(url: URL(fileURLWithPath: $0.key, isDirectory: true), date: $0.value) }
            .sorted { $0.date > $1.date }
            .prefix(count).map { $0 }
    }

    private static func load() -> [(String, Date)] {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] else { return [] }
        return raw.compactMap { d in
            guard let p = d["path"] as? String, let t = d["date"] as? Double else { return nil }
            return (p, Date(timeIntervalSince1970: t))
        }
    }

    private static func save(_ entries: [(String, Date)]) {
        UserDefaults.standard.set(entries.map { ["path": $0.0, "date": $0.1.timeIntervalSince1970] }, forKey: key)
    }

    static func describe(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "Today, \(time)" }
        if cal.isDateInYesterday(date) { return "Yesterday, \(time)" }
        if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day()) + ", " + time
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// A minimal two-column table of recent projects: name (truncated) and when it was last opened.
struct RecentProjectsTable: View {
    @EnvironmentObject var model: AppModel
    // Loaded up front: `onAppear` never fires on a view with no content, so an empty-until-loaded
    // table would never load.
    @State private var entries: [RecentProjects.Entry] = RecentProjects.list(6)
    @State private var renaming: RecentProjects.Entry?
    @State private var newName = ""

    var body: some View {
        VStack {
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Recent").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Last opened")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    Rectangle().fill(Theme.border).frame(height: 1)
                    ForEach(entries) { e in
                        RecentRow(entry: e) { open(e) }
                            .contextMenu {
                                Button("Rename…") { renaming = e; newName = e.name }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
                            }
                    }
                }
                .frame(width: 440)
            }
        }
        .alert("Rename Project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let e = renaming, model.renameProject(at: e.url, to: newName) { entries = RecentProjects.list(6) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func open(_ e: RecentProjects.Entry) {
        model.openProject(at: e.url)
    }
}

private struct RecentRow: View {
    let entry: RecentProjects.Entry
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Text(entry.name)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(RecentProjects.describe(entry.date))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help(entry.url.path)
    }
}
