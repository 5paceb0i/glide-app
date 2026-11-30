import Foundation

public enum GlideError: Error, CustomStringConvertible {
    case message(String)
    public var description: String {
        switch self { case .message(let m): return m }
    }
}

/// A `.glide` project directory on disk.
public struct GlideProject {
    public let url: URL
    public var manifest: Manifest
    public var events: EventLog
    public var settings: RenderSettings
    public var edits: ProjectEdits
    /// Spoken words for captions (`transcript.json`); nil until captions are generated.
    public var transcript: Transcript?

    public init(url: URL, manifest: Manifest, events: EventLog, settings: RenderSettings = RenderSettings(),
                edits: ProjectEdits = ProjectEdits(), transcript: Transcript? = nil) {
        self.url = url
        self.manifest = manifest
        self.events = events
        self.settings = settings
        self.edits = edits
        self.transcript = transcript
    }

    public var screenURL: URL { url.appendingPathComponent("screen.mov") }
    public var cursorsURL: URL { url.appendingPathComponent("cursors", isDirectory: true) }
    public func cursorURL(id: String) -> URL { cursorsURL.appendingPathComponent("\(id).png") }
    public var manifestURL: URL { url.appendingPathComponent("manifest.json") }
    public var eventsURL: URL { url.appendingPathComponent("events.json") }
    public var settingsURL: URL { url.appendingPathComponent("settings.json") }
    public func fileURL(_ track: MediaTrack) -> URL { url.appendingPathComponent(track.file) }

    public static func load(from url: URL) throws -> GlideProject {
        let dec = JSONDecoder()
        let manifest = try dec.decode(Manifest.self, from: Data(contentsOf: url.appendingPathComponent("manifest.json")))
        let events = try dec.decode(EventLog.self, from: Data(contentsOf: url.appendingPathComponent("events.json"))).sorted()
        var settings = RenderSettings()
        let sURL = url.appendingPathComponent("settings.json")
        if FileManager.default.fileExists(atPath: sURL.path) {
            settings = try RenderSettings.decode(from: Data(contentsOf: sURL))
        }
        return GlideProject(url: url, manifest: manifest, events: events, settings: settings, edits: loadEdits(from: url),
                           transcript: loadTranscript(from: url))
    }

    /// `name` made safe for a file name: no / or :, one line, no leading or trailing dots or
    /// spaces, single spaces, at most `maxLength` characters (cut with "…").
    public static func safeName(_ name: String, maxLength: Int = 100) -> String {
        var s = name
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        if s.count > maxLength { s = String(s.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        return s
    }

    /// Renames the project folder at `url` to "<name>.glide" in the same folder and returns its new
    /// URL. Fails if the name is empty or another project already has it.
    public static func rename(at url: URL, to name: String) throws -> URL {
        let safe = safeName(name)
        guard !safe.isEmpty else { throw GlideError.message("Enter a name for the project.") }
        let dest = url.deletingLastPathComponent().appendingPathComponent(safe + ".glide", isDirectory: true)
        if dest.standardizedFileURL.path == url.standardizedFileURL.path { return url }
        // Same folder with different capitalisation (case-insensitive disks) is a rename, not a clash.
        let sameItem = dest.standardizedFileURL.path.lowercased() == url.standardizedFileURL.path.lowercased()
        if !sameItem && FileManager.default.fileExists(atPath: dest.path) {
            throw GlideError.message("A project named “\(safe)” already exists.")
        }
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }

    /// This project at another location (after its folder was moved or renamed).
    public func moved(to newURL: URL) -> GlideProject {
        GlideProject(url: newURL, manifest: manifest, events: events, settings: settings, edits: edits, transcript: transcript)
    }

    /// Creates the directory structure (project dir + cursors/).
    public static func createDirectories(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("cursors"), withIntermediateDirectories: true)
    }

    public func saveManifest() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: manifestURL, options: .atomic)
    }

    public func save(includeSettings: Bool = true) throws {
        try GlideProject.createDirectories(at: url)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: manifestURL, options: .atomic)
        let compact = JSONEncoder()
        try compact.encode(events).write(to: eventsURL, options: .atomic)
        if includeSettings {
            try settings.encoded().write(to: settingsURL, options: .atomic)
        }
    }
}
