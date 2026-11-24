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

    public init(url: URL, manifest: Manifest, events: EventLog, settings: RenderSettings = RenderSettings(),
                edits: ProjectEdits = ProjectEdits()) {
        self.url = url
        self.manifest = manifest
        self.events = events
        self.settings = settings
        self.edits = edits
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
        return GlideProject(url: url, manifest: manifest, events: events, settings: settings, edits: loadEdits(from: url))
    }

    /// Creates the directory structure (project dir + cursors/).
    public static func createDirectories(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("cursors"), withIntermediateDirectories: true)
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
