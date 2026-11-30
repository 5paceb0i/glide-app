import AppKit
import Combine
import GlideCore
import SwiftUI

/// Area mode of the recording bar: a rectangle on one display, drawn over a dimmed screen. Drag
/// inside it to move it, drag its handles to resize it, drag anywhere else to draw a new one. A card
/// next to it has its exact size and position, an aspect ratio and Start Recording.

// MARK: - Helpers

enum CaptureAreaInfo {
    /// Smallest area, in recorded pixels.
    static let minPixels = 150.0

    static func screen(_ display: UInt32) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
    }

    /// Recorded pixels per point of `display`.
    static func scale(_ display: UInt32) -> Double {
        Double(screen(display)?.backingScaleFactor ?? 2)
    }

    static func pixelSize(_ a: CaptureArea) -> (w: Int, h: Int) {
        let s = scale(a.display)
        return (Int((a.width * s).rounded()), Int((a.height * s).rounded()))
    }

    /// The area last used (or a centred one on the display under the pointer).
    static func initial() -> CaptureArea {
        if let d = UserDefaults.standard.data(forKey: "captureArea"), let a = try? JSONDecoder().decode(CaptureArea.self, from: d),
           screen(a.display) != nil {
            return clamped(a)
        }
        let id = CaptureChoices.displayUnderMouse()
        let b = CGDisplayBounds(id)
        let w = (b.width * 0.6).rounded(), h = (b.height * 0.6).rounded()
        return CaptureArea(display: id, rect: CGRect(x: (b.midX - w / 2).rounded(), y: (b.midY - h / 2).rounded(), width: w, height: h))
    }

    static func remember(_ a: CaptureArea) {
        if let d = try? JSONEncoder().encode(a) { UserDefaults.standard.set(d, forKey: "captureArea") }
    }

    /// Inside its display and at least the minimum size.
    static func clamped(_ a: CaptureArea) -> CaptureArea {
        let b = CGDisplayBounds(a.display)
        let m = minPixels / scale(a.display)
        var r = a.rect
        r.size.width = min(max(r.width, m), b.width)
        r.size.height = min(max(r.height, m), b.height)
        r.origin.x = min(max(r.minX, b.minX), b.maxX - r.width)
        r.origin.y = min(max(r.minY, b.minY), b.maxY - r.height)
        return CaptureArea(display: a.display, rect: r)
    }
}

/// Aspect presets of the card's menu.
struct AreaAspect: Hashable {
    var name: String
    var ratio: Double

    static let all = [AreaAspect(name: "16:9", ratio: 16.0 / 9), AreaAspect(name: "4:3", ratio: 4.0 / 3),
                      AreaAspect(name: "1:1", ratio: 1), AreaAspect(name: "4:5", ratio: 4.0 / 5),
                      AreaAspect(name: "9:16", ratio: 9.0 / 16)]
}

/// The selection shared by the overlays of every display.
@MainActor
final class AreaSelection: ObservableObject {
    @Published var area: CaptureArea { didSet { onChange?() } }
    /// Locked aspect ratio (width / height), or nil for free.
    @Published var aspect: AreaAspect? { didSet { if let aspect { apply(aspect) } } }
    /// A short note under the card (e.g. the minimum size was reached).
    @Published var notice: String?
    /// Called after every change (the overlays redraw).
    var onChange: (() -> Void)?
    private var noticeTask: Task<Void, Never>?

    init() { area = CaptureAreaInfo.initial() }

    var scale: Double { CaptureAreaInfo.scale(area.display) }
    var displayBounds: CGRect { CGDisplayBounds(area.display) }
    var minPoints: Double { CaptureAreaInfo.minPixels / scale }

    func show(notice text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func minimumNotice() {
        show(notice: "The smallest area is \(Int(CaptureAreaInfo.minPixels)) × \(Int(CaptureAreaInfo.minPixels)) px.")
    }

    /// Keeps the centre and width, sets the height from `aspect` (fitted to the display).
    func apply(_ aspect: AreaAspect) {
        let r = area.rect, b = displayBounds
        var w = r.width, h = w / aspect.ratio
        if h > b.height { h = b.height; w = h * aspect.ratio }
        if w > b.width { w = b.width; h = w / aspect.ratio }
        if w < minPoints || h < minPoints {
            let k = max(minPoints / w, minPoints / h)
            w *= k; h *= k
        }
        set(CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
    }

    /// Sets the rectangle (global points), kept inside the display and at least the minimum size.
    func set(_ r: CGRect, display: UInt32? = nil) {
        let a = CaptureAreaInfo.clamped(CaptureArea(display: display ?? area.display, rect: r))
        if a.width > r.width + 0.5 || a.height > r.height + 0.5 { minimumNotice() }
        area = a
    }

    // Numeric fields (pixels, relative to the display's top-left).
    var pixelRect: (x: Int, y: Int, w: Int, h: Int) {
        let s = scale, b = displayBounds, r = area.rect
        return (Int(((r.minX - b.minX) * s).rounded()), Int(((r.minY - b.minY) * s).rounded()),
                Int((r.width * s).rounded()), Int((r.height * s).rounded()))
    }

    func setField(x: Int? = nil, y: Int? = nil, w: Int? = nil, h: Int? = nil) {
        let s = scale, b = displayBounds
        var r = area.rect
        if let x { r.origin.x = b.minX + Double(x) / s }
        if let y { r.origin.y = b.minY + Double(y) / s }
        if let w { r.size.width = Double(w) / s }
        if let h { r.size.height = Double(h) / s }
        if w != nil || h != nil { aspect = nil }
        set(r)
    }

    func remember() { CaptureAreaInfo.remember(area) }

    /// Moves the area within its display: `x` / `y` 0 = left / top edge, 0.5 = centred, 1 = right /
    /// bottom edge (on whole points, so a centred area stays sharp).
    func align(x: Double? = nil, y: Double? = nil) {
        let b = displayBounds
        var r = area.rect
        if let x { r.origin.x = (b.minX + (b.width - r.width) * x).rounded() }
        if let y { r.origin.y = (b.minY + (b.height - r.height) * y).rounded() }
        set(r)
        remember()
    }
}

// MARK: - Overlays

extension NSWindow.Level {
    /// Same level as the display/window target overlays: above normal windows, below the bar.
    static let glideAreaOverlay = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
}

/// One dimming panel per display; the one holding the area draws it and its card.
@MainActor
final class AreaOverlays {
    typealias Start = (CaptureTarget, String) -> Void

    private(set) var isShown = false
    private var panels: [AreaPanel] = []
    private var selection: AreaSelection?
    private let frame = RecordingFrame()

    func show(onStart: @escaping Start, onCancel: @escaping () -> Void) {
        hide()
        let sel = AreaSelection()
        selection = sel
        let start: () -> Void = { [weak self, weak sel] in
            guard let self, let sel else { return }
            sel.remember()
            let px = CaptureAreaInfo.pixelSize(sel.area)
            let area = sel.area
            self.hide()
            onStart(.area(area), "Area · \(px.w) × \(px.h)")
        }
        for screen in NSScreen.screens {
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let panel = AreaPanel(screen: screen, display: n.uint32Value, selection: sel, onStart: start, onCancel: onCancel)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.16; panel.animator().alphaValue = 1 }
            panels.append(panel)
        }
        sel.onChange = { [weak self] in self?.panels.forEach { $0.canvas.refresh() } }
        isShown = true
    }

    func hide() {
        selection?.remember()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        selection = nil
        isShown = false
    }

    /// A thin outline just outside the area while it is recorded (Glide's windows aren't recorded).
    func showRecordingFrame(_ area: CaptureArea) {
        frame.present(around: area.rect)
    }

    func hideRecordingFrame() {
        frame.hide()
    }
}

private final class AreaPanel: NSPanel {
    let canvas: AreaCanvasView

    init(screen: NSScreen, display: UInt32, selection: AreaSelection, onStart: @escaping () -> Void, onCancel: @escaping () -> Void) {
        canvas = AreaCanvasView(display: display, selection: selection, onStart: onStart, onCancel: onCancel)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .glideAreaOverlay
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        // Catch every click, also over the clear hole of the area: by default the window server
        // passes clicks on fully transparent pixels through to the windows below.
        ignoresMouseEvents = false
        contentView = canvas
        setFrame(screen.frame, display: false)
    }

    // Key, so the card's number fields can be typed in (without activating another app).
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws the dimmed screen with the area cut out, its border, guides and handles; handles the
/// mouse (move, resize, draw a new area) and hosts the card.
private final class AreaCanvasView: NSView {
    let display: UInt32
    let selection: AreaSelection
    let onStart: () -> Void
    let onCancel: () -> Void
    private let card: NSHostingView<AreaCard>

    private enum Drag {
        case move(start: CGRect, from: CGPoint)
        case resize(handle: Handle, start: CGRect)
        case create(from: CGPoint)
    }
    private var drag: Drag?
    private var dragging = false

    /// Handle position: -1 / 0 / 1 for left / centre / right and top / middle / bottom.
    private struct Handle: Equatable { var dx: Int; var dy: Int }
    private static let handles: [Handle] = [-1, 0, 1].flatMap { x in [-1, 0, 1].compactMap { y in x == 0 && y == 0 ? nil : Handle(dx: x, dy: y) } }
    private static let handleRadius: CGFloat = 6

    init(display: UInt32, selection: AreaSelection, onStart: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.display = display
        self.selection = selection
        self.onStart = onStart
        self.onCancel = onCancel
        card = FirstMouseHostingView(rootView: AreaCard(selection: selection, onStart: onStart))
        super.init(frame: .zero)
        // The card's frame must match what it draws, or clicks on it fall through to the canvas.
        card.sizingOptions = [.intrinsicContentSize]
        addSubview(card)
        noticeSub = selection.$notice.sink { [weak self] _ in
            DispatchQueue.main.async { self?.placeCard() }
        }
        refresh()
    }

    private var noticeSub: AnyCancellable?

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The display's bounds in global points (top-left origin); view coordinates are relative to it.
    private var displayBounds: CGRect { CGDisplayBounds(display) }
    private var holdsArea: Bool { selection.area.display == display }
    /// The area in view coordinates.
    private var areaRect: CGRect { selection.area.rect.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY) }

    func refresh() {
        needsDisplay = true
        placeCard()
        window?.invalidateCursorRects(for: self)
    }

    override func layout() {
        super.layout()
        placeCard()
    }

    /// Below the area if it fits (clear of the recording bar), else above it, else inside it.
    private func placeCard() {
        card.isHidden = !holdsArea || dragging
        guard holdsArea else { return }
        card.layoutSubtreeIfNeeded()
        var size = card.intrinsicContentSize
        if size.width <= 0 || size.height <= 0 || size.width == NSView.noIntrinsicMetric { size = card.fittingSize }
        let r = areaRect, W = bounds.width, H = bounds.height
        let gap: CGFloat = 14, barRoom: CGFloat = 110
        var y = r.maxY + gap
        if y + size.height > H - barRoom {
            y = r.minY - gap - size.height
            if y < 12 { y = r.maxY - gap - size.height }
        }
        let x = min(max(r.midX - size.width / 2, 12), max(W - size.width - 12, 12))
        let f = CGRect(x: x.rounded(), y: max(y, 12).rounded(), width: size.width, height: size.height)
        if card.frame != f { card.frame = f }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let all = bounds
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        guard holdsArea else {
            ctx.fill(all)
            let text = NSAttributedString(string: "Drag to select an area on this display", attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.85),
            ])
            let s = text.size()
            text.draw(at: CGPoint(x: all.midX - s.width / 2, y: all.midY - s.height / 2))
            return
        }
        let r = areaRect
        let path = CGMutablePath()
        path.addRect(all)
        path.addRect(r)
        ctx.addPath(path)
        ctx.fillPath(using: .evenOdd)
        // Not quite clear, so the area takes the mouse instead of the apps below (invisible).
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.004).cgColor)
        ctx.fill(r)

        // Rule-of-thirds guides.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        for k in 1...2 {
            let fx = r.minX + r.width * CGFloat(k) / 3, fy = r.minY + r.height * CGFloat(k) / 3
            ctx.move(to: CGPoint(x: fx, y: r.minY)); ctx.addLine(to: CGPoint(x: fx, y: r.maxY))
            ctx.move(to: CGPoint(x: r.minX, y: fy)); ctx.addLine(to: CGPoint(x: r.maxX, y: fy))
        }
        ctx.strokePath()

        // Border: white with a dark hairline outside, visible on light and dark content.
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(r.insetBy(dx: -1.5, dy: -1.5))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(r.insetBy(dx: -0.25, dy: -0.25))

        // Handles.
        for h in Self.handles {
            let c = handlePoint(h, r)
            let d = Self.handleRadius
            let circle = CGRect(x: c.x - d, y: c.y - d, width: 2 * d, height: 2 * d)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: circle.insetBy(dx: 0.5, dy: 0.5))
        }

        // Size while dragging (the card is hidden then).
        if dragging {
            let px = selection.pixelRect
            let text = NSAttributedString(string: "\(px.w) × \(px.h)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white,
            ])
            let s = text.size()
            var p = CGPoint(x: r.midX - s.width / 2, y: r.maxY + 12)
            if p.y + s.height + 8 > all.maxY { p.y = r.maxY - s.height - 16 }
            let pill = CGRect(x: p.x - 8, y: p.y - 3, width: s.width + 16, height: s.height + 6)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.7).cgColor)
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
            ctx.fillPath()
            text.draw(at: p)
        }
    }

    private func handlePoint(_ h: Handle, _ r: CGRect) -> CGPoint {
        CGPoint(x: h.dx < 0 ? r.minX : h.dx > 0 ? r.maxX : r.midX, y: h.dy < 0 ? r.minY : h.dy > 0 ? r.maxY : r.midY)
    }

    private func handle(at p: CGPoint) -> Handle? {
        guard holdsArea else { return nil }
        let r = areaRect
        return Self.handles.first { h in
            let c = handlePoint(h, r)
            return hypot(c.x - p.x, c.y - p.y) <= Self.handleRadius + 5
        }
    }

    // MARK: Cursor

    private static let plusCursor: NSCursor = {
        let size = NSSize(width: 22, height: 22)
        let img = NSImage(size: size, flipped: false) { rect in
            let c = NSPoint(x: rect.midX, y: rect.midY)
            func bar(_ w: CGFloat, _ l: CGFloat, _ color: NSColor) {
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: c.x - l / 2, y: c.y - w / 2, width: l, height: w), xRadius: w / 2, yRadius: w / 2).fill()
                NSBezierPath(roundedRect: NSRect(x: c.x - w / 2, y: c.y - l / 2, width: w, height: l), xRadius: w / 2, yRadius: w / 2).fill()
            }
            bar(5, 20, NSColor.black.withAlphaComponent(0.55))
            bar(2.2, 17, .white)
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 11, y: 11))
    }()

    private func cursor(at p: CGPoint) -> NSCursor {
        if let h = handle(at: p) {
            if h.dx == 0 { return .resizeUpDown }
            if h.dy == 0 { return .resizeLeftRight }
            return .crosshair
        }
        if holdsArea && areaRect.contains(p) { return .openHand }
        return Self.plusCursor
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }
    override func mouseEntered(with event: NSEvent) { updateCursor(event) }

    private func updateCursor(_ event: NSEvent) {
        guard drag == nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if card.frame.contains(p) && !card.isHidden { NSCursor.arrow.set(); return }
        cursor(at: p).set()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let h = handle(at: p) {
            drag = .resize(handle: h, start: areaRect)
        } else if holdsArea && areaRect.contains(p) {
            drag = .move(start: areaRect, from: p)
            NSCursor.closedHand.set()
        } else {
            drag = .create(from: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = clampToBounds(convert(event.locationInWindow, from: nil))
        let b = displayBounds
        if !dragging { dragging = true; placeCard() }
        let minP = selection.minPoints
        switch drag {
        case .move(let start, let from):
            var dx = p.x - from.x, dy = p.y - from.y
            // ⇧: only along the axis moved most (straight left/right or up/down).
            if event.modifierFlags.contains(.shift) { if abs(dx) >= abs(dy) { dy = 0 } else { dx = 0 } }
            var r = start.offsetBy(dx: dx, dy: dy)
            r.origin.x = min(max(r.minX, 0), bounds.width - r.width)
            r.origin.y = min(max(r.minY, 0), bounds.height - r.height)
            selection.area = CaptureArea(display: display, rect: r.offsetBy(dx: b.minX, dy: b.minY))
        case .resize(let h, let start):
            selection.aspect = nil // a new size is no longer the chosen ratio
            let r = resized(start, handle: h, to: p, min: minP, symmetric: event.modifierFlags.contains(.option))
            selection.area = CaptureArea(display: display, rect: r.offsetBy(dx: b.minX, dy: b.minY))
        case .create(let from):
            selection.aspect = nil
            let w = abs(p.x - from.x), hgt = abs(p.y - from.y)
            let x = p.x < from.x ? from.x - w : from.x
            let y = p.y < from.y ? from.y - hgt : from.y
            var r = CGRect(x: x, y: y, width: w, height: hgt).intersection(bounds)
            if r.isNull { r = CGRect(origin: from, size: .zero) }
            selection.area = CaptureArea(display: display, rect: r.offsetBy(dx: b.minX, dy: b.minY))
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = nil
            dragging = false
            placeCard()
            needsDisplay = true
            updateCursor(event)
        }
        guard let d = drag, dragging else { return }
        let r = selection.area.rect
        if case .create = d, r.width < 4, r.height < 4 { return }
        // Grow to the minimum size if the drag ended smaller.
        if r.width < selection.minPoints - 0.5 || r.height < selection.minPoints - 0.5 {
            selection.minimumNotice()
            selection.set(r)
        }
        selection.remember()
    }

    private func clampToBounds(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    /// `start` with the edges of `handle` moved to `p`, at least `min` points.
    /// With `symmetric` (⌥ held), the opposite edge moves the other way: the centre stays put.
    private func resized(_ start: CGRect, handle h: Handle, to p: CGPoint, min m: CGFloat, symmetric: Bool) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        var hitMin = false
        if symmetric {
            // Half-size along each dragged axis, from the centre; kept on the display.
            if h.dx != 0 {
                var half = abs(p.x - start.midX)
                if half < m / 2 { half = m / 2; hitMin = true }
                half = min(half, start.midX, bounds.width - start.midX)
                minX = start.midX - half; maxX = start.midX + half
            }
            if h.dy != 0 {
                var half = abs(p.y - start.midY)
                if half < m / 2 { half = m / 2; hitMin = true }
                half = min(half, start.midY, bounds.height - start.midY)
                minY = start.midY - half; maxY = start.midY + half
            }
        } else {
            if h.dx < 0 { minX = min(p.x, maxX - m); hitMin = hitMin || p.x > maxX - m }
            if h.dx > 0 { maxX = max(p.x, minX + m); hitMin = hitMin || p.x < minX + m }
            if h.dy < 0 { minY = min(p.y, maxY - m); hitMin = hitMin || p.y > maxY - m }
            if h.dy > 0 { maxY = max(p.y, minY + m); hitMin = hitMin || p.y < minY + m }
        }
        let r = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if hitMin { selection.minimumNotice() }
        return r
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 36, 76: onStart() // Return, Enter
        case 53: onCancel() // Esc
        case 123: nudge(-step, 0)
        case 124: nudge(step, 0)
        case 125: nudge(0, step)
        case 126: nudge(0, -step)
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        guard holdsArea else { return }
        selection.set(selection.area.rect.offsetBy(dx: dx, dy: dy))
        selection.remember()
    }
}

// MARK: - Card

/// Size, position, aspect ratio and Start Recording, next to the area.
private struct AreaCard: View {
    @ObservedObject var selection: AreaSelection
    let onStart: () -> Void

    var body: some View {
        let px = selection.pixelRect
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    label("Size")
                    AreaNumberField(value: px.w) { selection.setField(w: $0) }
                    Text("×").foregroundStyle(.white.opacity(0.6))
                    AreaNumberField(value: px.h) { selection.setField(h: $0) }
                    unit
                }
                GridRow {
                    label("Position")
                    AreaNumberField(value: px.x) { selection.setField(x: $0) }
                    Color.clear.frame(width: 1, height: 1)
                    AreaNumberField(value: px.y) { selection.setField(y: $0) }
                    unit
                }
            }
            HStack(spacing: 8) {
                label("Ratio")
                aspectMenu
            }
            HStack(spacing: 8) {
                label("Align")
                HStack(spacing: 2) {
                    alignButton("align.horizontal.left", "Align to the left edge") { selection.align(x: 0) }
                    alignButton("align.horizontal.center", "Centre horizontally") { selection.align(x: 0.5) }
                    alignButton("align.horizontal.right", "Align to the right edge") { selection.align(x: 1) }
                }
                HStack(spacing: 2) {
                    alignButton("align.vertical.top", "Align to the top edge") { selection.align(y: 0) }
                    alignButton("align.vertical.center", "Centre vertically") { selection.align(y: 0.5) }
                    alignButton("align.vertical.bottom", "Align to the bottom edge") { selection.align(y: 1) }
                }
            }
            Button(action: onStart) {
                Label("Start Recording", systemImage: "record.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SolidRedButtonStyle())
            .help("Start recording this area (Return)")
            if let n = selection.notice {
                Text(n)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.11).opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.15), value: selection.notice)
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.55)).frame(width: 58, alignment: .leading)
    }

    private var unit: some View {
        Text("px").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
    }

    private func alignButton(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 12)) }
            .buttonStyle(IconButtonStyle(size: 28))
            .help(help)
    }

    private var aspectMenu: some View {
        Menu {
            Button { selection.aspect = nil } label: { check("Free", selection.aspect == nil) }
            Divider()
            ForEach(AreaAspect.all, id: \.self) { a in
                Button { selection.aspect = a } label: { check(a.name, selection.aspect == a) }
            }
        } label: {
            Label(selection.aspect?.name ?? "Free", systemImage: "aspectratio")
        }
        .menuStyle(.button)
        .buttonStyle(GlideButtonStyle(kind: .secondary))
        .fixedSize()
        .help("Make the area a common shape. Changing its size makes it free again.")
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        on ? AnyView(Label(title, systemImage: "checkmark")) : AnyView(Text(title))
    }
}

/// A whole-number field: shows `value`, applies what is typed on Return or when it loses focus.
/// While it has the cursor, ↑ / ↓ add or take 1 (10 with Shift).
private struct AreaNumberField: View {
    let value: Int
    let commit: (Int) -> Void
    @State private var draft = ""
    @State private var keyMonitor: Any?
    @State private var stepping = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: 70, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(focused ? 0.1 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Theme.accent : Color.white.opacity(0.1)))
            .focused($focused)
            .onAppear { draft = String(value) }
            .onChange(of: value) { _, v in
                // Typing isn't overwritten; an applied ↑ / ↓ step is shown as clamped.
                if !focused || stepping { draft = String(v) }
                stepping = false
            }
            .onSubmit { apply(); focused = false }
            .onChange(of: focused) { _, f in
                if f { watchArrows() } else { stopWatchingArrows(); apply() }
            }
            .onDisappear { stopWatchingArrows() }
    }

    /// The text field's editor would move the caret on ↑ / ↓; step the value instead.
    private func watchArrows() {
        stopWatchingArrows()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard focused, e.keyCode == 126 || e.keyCode == 125 else { return e }
            let step = e.modifierFlags.contains(.shift) ? 10 : 1
            // `draft` is state (current); `value` here would be the one this closure was made with.
            guard let current = Int(draft.filter(\.isNumber)) else { return nil }
            let next = max(current + (e.keyCode == 126 ? step : -step), 0)
            draft = String(next)
            stepping = true
            commit(next) // a clamped result comes back through onChange(of: value)
            return nil
        }
    }

    private func stopWatchingArrows() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }

    private func apply() {
        let digits = draft.filter(\.isNumber)
        if let v = Int(digits), v != value { commit(v) }
        draft = String(value)
        // The value may be clamped; show what was applied once the selection updates.
        DispatchQueue.main.async { if !focused { draft = String(value) } }
    }
}

// MARK: - Recording frame

/// Outline around the recorded area: four thin strips just outside it, so no Glide window covers
/// the area (clicks over Glide's own windows are left out of the recording's click log). They
/// belong to Glide, so they are not in the recording either.
@MainActor
final class RecordingFrame {
    private var strips: [NSPanel] = []
    static let width: CGFloat = 2
    static let gap: CGFloat = 2

    /// `rect` in global points (top-left origin).
    func present(around rect: CGRect) {
        hide()
        let h = NSScreen.screens.first?.frame.height ?? 0
        let r = NSRect(x: rect.minX, y: h - rect.maxY, width: rect.width, height: rect.height)
        let o = r.insetBy(dx: -(Self.gap + Self.width), dy: -(Self.gap + Self.width))
        let t = Self.width
        for f in [NSRect(x: o.minX, y: o.maxY - t, width: o.width, height: t), // top
                  NSRect(x: o.minX, y: o.minY, width: o.width, height: t), // bottom
                  NSRect(x: o.minX, y: o.minY, width: t, height: o.height), // left
                  NSRect(x: o.maxX - t, y: o.minY, width: t, height: o.height)] { // right
            let p = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = NSColor.systemRed.withAlphaComponent(0.85)
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .glideAreaOverlay
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.setFrame(f, display: false)
            p.orderFrontRegardless()
            strips.append(p)
        }
    }

    func hide() {
        strips.forEach { $0.orderOut(nil) }
        strips = []
    }
}
