import Foundation

/// All times are seconds relative to the first video frame PTS.
/// All positions are source-video pixel coordinates with a top-left origin.
public struct MouseEvent: Codable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    public init(t: Double, x: Double, y: Double) { self.t = t; self.x = x; self.y = y }
}

public struct ClickEvent: Codable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    /// "left" | "right" | "other"
    public var button: String
    /// "down" | "up"
    public var phase: String
    public init(t: Double, x: Double, y: Double, button: String = "left", phase: String = "down") {
        self.t = t; self.x = x; self.y = y; self.button = button; self.phase = phase
    }
}

public struct ScrollEvent: Codable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    public var dx: Double
    public var dy: Double
    public init(t: Double, x: Double, y: Double, dx: Double, dy: Double) {
        self.t = t; self.x = x; self.y = y; self.dx = dx; self.dy = dy
    }
}

public struct KeyEvent: Codable, Equatable {
    public var t: Double
    /// "char" | "modifierCombo" | "enter" | "delete" | "tab" | "escape" | "arrow" | "modifier".
    public var kind: String
    /// Display label for shortcuts and named keys ("⌘C", "↩"); nil for plain typing, which is
    /// never stored (see `Keystrokes.label`).
    public var label: String? = nil
    public init(t: Double, kind: String, label: String? = nil) { self.t = t; self.kind = kind; self.label = label }
}

public struct CursorEvent: Codable, Equatable {
    public var t: Double
    /// Sprite id: `cursors/<id>.png`.
    public var id: String
    /// Hotspot and size in source pixels (the size the cursor appears on the raw screen).
    public var hotspotX: Double
    public var hotspotY: Double
    public var w: Double
    public var h: Double
    public init(t: Double, id: String, hotspotX: Double, hotspotY: Double, w: Double, h: Double) {
        self.t = t; self.id = id; self.hotspotX = hotspotX; self.hotspotY = hotspotY; self.w = w; self.h = h
    }
}

public struct FocusRect: Codable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public init(t: Double, x: Double, y: Double, w: Double, h: Double) {
        self.t = t; self.x = x; self.y = y; self.w = w; self.h = h
    }
}

public struct EventLog: Codable, Equatable {
    public var mouse: [MouseEvent] = []
    public var clicks: [ClickEvent] = []
    public var scrolls: [ScrollEvent] = []
    public var keys: [KeyEvent] = []
    public var cursors: [CursorEvent] = []
    public var focusRects: [FocusRect]? = nil

    public init(mouse: [MouseEvent] = [], clicks: [ClickEvent] = [], scrolls: [ScrollEvent] = [],
                keys: [KeyEvent] = [], cursors: [CursorEvent] = [], focusRects: [FocusRect]? = nil) {
        self.mouse = mouse; self.clicks = clicks; self.scrolls = scrolls
        self.keys = keys; self.cursors = cursors; self.focusRects = focusRects
    }

    /// Returns a copy with every list sorted by time (stable).
    public func sorted() -> EventLog {
        var c = self
        c.mouse = mouse.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        c.clicks = clicks.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        c.scrolls = scrolls.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        c.keys = keys.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        c.cursors = cursors.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        c.focusRects = focusRects?.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        return c
    }
}

extension EventLog {
    /// Drops positional events outside the screen (with a small margin), e.g. synthetic
    /// off-screen clicks macOS posts during menu tracking. Keys and cursor shapes are kept.
    public func onScreen(width W: Double, height H: Double, margin: Double = 2) -> EventLog {
        func ok(_ x: Double, _ y: Double) -> Bool { x >= -margin && y >= -margin && x <= W + margin && y <= H + margin }
        var c = self
        c.mouse = mouse.filter { ok($0.x, $0.y) }
        c.clicks = clicks.filter { ok($0.x, $0.y) }
        c.scrolls = scrolls.filter { ok($0.x, $0.y) }
        return c
    }
}

extension EventLog {
    /// A copy with every timestamp multiplied by `k` (k = 1 / speed maps recording time to
    /// timeline time for a sped-up clip).
    public func timeScaled(by k: Double) -> EventLog {
        guard k != 1 else { return self }
        var c = self
        for i in c.mouse.indices { c.mouse[i].t *= k }
        for i in c.clicks.indices { c.clicks[i].t *= k }
        for i in c.scrolls.indices { c.scrolls[i].t *= k }
        for i in c.keys.indices { c.keys[i].t *= k }
        for i in c.cursors.indices { c.cursors[i].t *= k }
        if let f = c.focusRects { c.focusRects = f.map { var r = $0; r.t *= k; return r } }
        return c
    }
}

extension EventLog {
    /// A copy with every position moved by (dx, dy) (e.g. into a crop's coordinates).
    public func translated(dx: Double, dy: Double) -> EventLog {
        guard dx != 0 || dy != 0 else { return self }
        var c = self
        for i in c.mouse.indices { c.mouse[i].x += dx; c.mouse[i].y += dy }
        for i in c.clicks.indices { c.clicks[i].x += dx; c.clicks[i].y += dy }
        for i in c.scrolls.indices { c.scrolls[i].x += dx; c.scrolls[i].y += dy }
        if let f = c.focusRects { c.focusRects = f.map { var r = $0; r.x += dx; r.y += dy; return r } }
        return c
    }
}
