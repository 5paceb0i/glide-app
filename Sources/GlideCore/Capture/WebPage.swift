import ApplicationServices
import CoreGraphics
import Foundation

/// The website shown in a window (browsers), read through the Accessibility API: the window's
/// document URL (Safari), else the URL of its web area (Chrome and other Chromium browsers).
public enum WebPage {
    /// The host of the web page in the window `windowID` of process `pid`, without "www."
    /// (e.g. "github.com"); nil if the window shows no http(s) page or it can't be read.
    public static func host(pid: pid_t, windowID: CGWindowID) -> String? {
        guard let url = url(pid: pid, windowID: windowID) else { return nil }
        return displayHost(url)
    }

    /// "github.com" for https://www.github.com/…; nil for anything but http(s) with a host.
    public static func displayHost(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var h = url.host?.lowercased(), !h.isEmpty else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    static func url(pid: pid_t, windowID: CGWindowID) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let window = axWindow(app: app, windowID: windowID) else { return nil }
        if let s: String = attribute(window, kAXDocumentAttribute), let u = URL(string: s), displayHost(u) != nil { return u }
        return webAreaURL(in: window)
    }

    /// The AX window matching the CG window: same frame (both top-left global points), else title.
    private static func axWindow(app: AXUIElement, windowID: CGWindowID) -> AXUIElement? {
        guard let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute), !windows.isEmpty else { return nil }
        let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first
        let title = info?[kCGWindowName as String] as? String
        var bounds = CGRect.null
        if let b = info?[kCGWindowBounds as String] as CFTypeRef?, CFGetTypeID(b) == CFDictionaryGetTypeID() {
            bounds = CGRect(dictionaryRepresentation: b as! CFDictionary) ?? .null
        }
        if !bounds.isNull, let w = windows.first(where: { frame(of: $0).map { close($0, bounds) } ?? false }) { return w }
        if let title, !title.isEmpty, let w = windows.first(where: { (attribute($0, kAXTitleAttribute) as String?) == title }) { return w }
        return windows.count == 1 ? windows[0] : nil
    }

    /// Breadth-first search (bounded) for the first web area with a web URL; doesn't descend into pages.
    private static func webAreaURL(in window: AXUIElement) -> URL? {
        var queue = [window]
        var visited = 0
        while !queue.isEmpty && visited < 400 {
            let e = queue.removeFirst()
            visited += 1
            if (attribute(e, kAXRoleAttribute) as String?) == "AXWebArea" {
                if let u: URL = attribute(e, kAXURLAttribute), displayHost(u) != nil { return u }
                continue
            }
            if let children: [AXUIElement] = attribute(e, kAXChildrenAttribute) { queue.append(contentsOf: children) }
        }
        return nil
    }

    private static func frame(of e: AXUIElement) -> CGRect? {
        guard let p: AXValue = attribute(e, kAXPositionAttribute), let s: AXValue = attribute(e, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p, .cgPoint, &origin), AXValueGetValue(s, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
}
