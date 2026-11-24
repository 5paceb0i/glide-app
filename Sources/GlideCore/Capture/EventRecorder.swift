import ApplicationServices
import CoreMedia
import Foundation

/// Listen-only CGEvent tap on its own thread. Every event is stamped in the callback with the
/// host clock (`CMClockGetHostTimeClock`) — the same clock as ScreenCaptureKit frame PTS.
final class EventRecorder {
    enum Kind {
        case move
        case down(String)
        case up(String)
        case scroll(dx: Double, dy: Double)
        case key(String, label: String?)
    }

    struct Raw {
        var host: Double
        var kind: Kind
        /// Global display points, top-left origin.
        var location: CGPoint
    }

    struct RawFocus {
        var host: Double
        var rect: CGRect // global points
    }

    private let lock = NSLock()
    private var raw: [Raw] = []
    private var focus: [RawFocus] = []
    /// Host times of mouse-downs that landed on one of Glide's own windows (menu bar item, its menu).
    private var ownClicks = Set<Double>()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private let axQueue = DispatchQueue(label: "glide.capture.ax", qos: .utility)
    private let collectFocusRects: Bool

    init(collectFocusRects: Bool = true) {
        self.collectFocusRects = collectFocusRects
    }

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func start() throws {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                    .scrollWheel, .keyDown, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: eventTapCallback, userInfo: refcon) else {
            throw GlideError.message("Could not create the input event tap. Grant Glide the Accessibility permission.")
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.source = source
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else { return }
            self.runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "glide.capture.events"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        ready.wait()
        // Initial cursor position, so the track starts in the right place.
        if let loc = CGEvent(source: nil)?.location { append(Raw(host: Self.now(), kind: .move, location: loc)) }
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let rl = runLoop { CFRunLoopStop(rl) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; source = nil; runLoop = nil; thread = nil
        axQueue.sync {} // flush pending focus lookups
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        let host = Self.now()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let loc = event.location
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            append(Raw(host: host, kind: .move, location: loc))
        case .leftMouseDown:
            append(Raw(host: host, kind: .down("left"), location: loc))
            inspectClick(at: loc, host: host, lookupFocus: collectFocusRects)
        case .rightMouseDown:
            append(Raw(host: host, kind: .down("right"), location: loc))
            inspectClick(at: loc, host: host, lookupFocus: false)
        case .otherMouseDown:
            append(Raw(host: host, kind: .down("other"), location: loc))
            inspectClick(at: loc, host: host, lookupFocus: false)
        case .leftMouseUp: append(Raw(host: host, kind: .up("left"), location: loc))
        case .rightMouseUp: append(Raw(host: host, kind: .up("right"), location: loc))
        case .otherMouseUp: append(Raw(host: host, kind: .up("other"), location: loc))
        case .scrollWheel:
            let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
            append(Raw(host: host, kind: .scroll(dx: dx, dy: dy), location: loc))
        case .keyDown:
            append(Raw(host: host, kind: .key(Self.keyKind(event), label: Self.keyLabel(event)), location: loc))
        case .flagsChanged:
            append(Raw(host: host, kind: .key("modifier", label: nil), location: loc))
        default:
            break
        }
    }

    /// Label for shortcuts and named keys; nil for plain typing (see `Keystrokes.label`). Auto-repeat
    /// presses are not labelled.
    static func keyLabel(_ e: CGEvent) -> String? {
        if e.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        var base: String?
        if let plain = e.copy() {
            // The key's character on the current layout without modifiers ("c" for ⌘C, not "ç" for ⌥C).
            plain.flags = []
            var len = 0
            var chars = [UniChar](repeating: 0, count: 4)
            plain.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &chars)
            if len > 0 { base = String(utf16CodeUnits: chars, count: len) }
        }
        return Keystrokes.label(keyCode: code, flags: e.flags, baseCharacter: base)
    }

    /// Classifies a key press without recording which character was typed.
    static func keyKind(_ e: CGEvent) -> String {
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        let flags = e.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { return "modifierCombo" }
        switch code {
        case 36, 76: return "enter"
        case 51, 117: return "delete"
        case 48: return "tab"
        case 53: return "escape"
        case 123, 124, 125, 126: return "arrow"
        default: return "char"
        }
    }

    func append(_ r: Raw) {
        lock.lock(); raw.append(r); lock.unlock()
    }

    /// Off the tap thread: marks clicks on Glide's own windows, and looks up the AX element under the click.
    private func inspectClick(at loc: CGPoint, host: Double, lookupFocus: Bool) {
        axQueue.async { [weak self] in
            if Self.isOwnWindow(at: loc) {
                guard let self else { return }
                self.lock.lock(); self.ownClicks.insert(host); self.lock.unlock()
                return
            }
            guard lookupFocus else { return }
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.25)
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(sys, Float(loc.x), Float(loc.y), &element) == .success, let element else { return }
            var posRef: CFTypeRef?, sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let posRef, let sizeRef,
                  CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return }
            var pos = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
            AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
            guard size.width > 0, size.height > 0 else { return }
            guard let self else { return }
            self.lock.lock()
            self.focus.append(RawFocus(host: host, rect: CGRect(origin: pos, size: size)))
            self.lock.unlock()
        }
    }

    /// Converts everything to the project event log: times relative to `origin` (host seconds of
    /// the first frame), positions in source pixels. For a window recording, `window` maps points
    /// through the window's frame at each event's time.
    func buildLog(origin: Double, duration: Double, mapper: CoordinateMapper, window: MovingWindowMapper? = nil) -> EventLog {
        lock.lock()
        let raws = raw.sorted { $0.host < $1.host }
        let focuses = focus.filter { !ownClicks.contains($0.host) }
        let own = ownClicks
        lock.unlock()
        var skipUp = Set<String>()

        func map(_ p: CGPoint, _ host: Double) -> (x: Double, y: Double) {
            (window?.mapper(at: host) ?? mapper).toSource(p)
        }
        // Positional events outside the recording are dropped: other displays, clicks outside the
        // recorded window, and the synthetic off-screen clicks (e.g. at 20000,20000 pt) that macOS
        // posts during menu tracking. In a window recording, pointer moves just outside it are kept,
        // so the cursor glides out over the edge (where the content mask clips it) instead of freezing.
        let srcW = window?.videoWidth ?? Double(mapper.displayFrame.width) * mapper.scale
        let srcH = window?.videoHeight ?? Double(mapper.displayFrame.height) * mapper.scale
        func inside(_ p: (x: Double, y: Double), margin: Double) -> Bool {
            p.x >= -margin && p.y >= -margin && p.x <= srcW + margin && p.y <= srcH + margin
        }
        func keep(_ r: Raw) -> Bool {
            switch r.kind {
            case .key: return true
            case .move where window != nil: return inside(map(r.location, r.host), margin: max(srcW, srcH) * 0.5)
            default: return inside(map(r.location, r.host), margin: 2)
            }
        }

        var log = EventLog()
        var lastBefore: Raw?
        for r in raws {
            let t = r.host - origin
            if !keep(r) { continue }
            if t < 0 {
                if case .move = r.kind { lastBefore = r }
                continue
            }
            if t > duration { break }
            let p = map(r.location, r.host)
            switch r.kind {
            case .move:
                log.mouse.append(MouseEvent(t: t, x: p.x, y: p.y))
            case .down(let b) where own.contains(r.host):
                skipUp.insert(b)
                log.mouse.append(MouseEvent(t: t, x: p.x, y: p.y))
            case .up(let b) where skipUp.contains(b):
                skipUp.remove(b)
                log.mouse.append(MouseEvent(t: t, x: p.x, y: p.y))
            case .down(let b):
                log.clicks.append(ClickEvent(t: t, x: p.x, y: p.y, button: b, phase: "down"))
                log.mouse.append(MouseEvent(t: t, x: p.x, y: p.y))
            case .up(let b):
                log.clicks.append(ClickEvent(t: t, x: p.x, y: p.y, button: b, phase: "up"))
                log.mouse.append(MouseEvent(t: t, x: p.x, y: p.y))
            case .scroll(let dx, let dy):
                log.scrolls.append(ScrollEvent(t: t, x: p.x, y: p.y, dx: dx, dy: dy))
            case .key(let kind, let label):
                log.keys.append(KeyEvent(t: t, kind: kind, label: label))
            }
        }
        if let b = lastBefore {
            let p = map(b.location, b.host)
            log.mouse.insert(MouseEvent(t: 0, x: p.x, y: p.y), at: 0)
        }
        let rects = focuses.compactMap { f -> FocusRect? in
            let t = f.host - origin
            guard t >= 0, t <= duration else { return nil }
            let r = (window?.mapper(at: f.host) ?? mapper).toSource(rect: f.rect)
            guard inside((r.x + r.w / 2, r.y + r.h / 2), margin: 2) else { return nil }
            return FocusRect(t: t, x: r.x, y: r.y, w: r.w, h: r.h)
        }
        log.focusRects = rects.isEmpty ? nil : rects
        return log.sorted()
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<EventRecorder>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}

extension EventRecorder {
    /// True if the frontmost on-screen window under `p` (global points) belongs to this process.
    static func isOwnWindow(at p: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list { // front to back
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            guard let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary), rect.contains(p) else { continue }
            return (w[kCGWindowOwnerPID as String] as? Int32) == me
        }
        return false
    }

    /// Test hook.
    func markOwnClick(host: Double) { lock.lock(); ownClicks.insert(host); lock.unlock() }
}
