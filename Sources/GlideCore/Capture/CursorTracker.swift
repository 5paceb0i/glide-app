import AppKit
import CryptoKit

/// Polls the system cursor (~30 Hz, main thread). Each distinct cursor image is saved once as
/// `cursors/<hash>.png` at its best resolution; shape changes are logged with host-clock times.
final class CursorTracker {
    struct Change {
        var host: Double
        var id: String
        var hotspot: CGPoint // points, top-left origin
        var size: CGSize     // points
    }

    private let directory: URL
    private var timer: Timer?
    private var lastID: String?
    private var saved = Set<String>()
    private(set) var changes: [Change] = []

    init(directory: URL) {
        self.directory = directory
    }

    /// Must be called on the main thread.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        poll()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let host = EventRecorder.now()
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        guard image.size.width > 0, image.size.height > 0 else { return }
        let maxPx = image.representations.map(\.pixelsWide).max() ?? Int(image.size.width)
        let pxW = max(maxPx, Int(image.size.width))
        var rect = CGRect(x: 0, y: 0, width: CGFloat(pxW), height: CGFloat(pxW) * image.size.height / image.size.width)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let data = cg.dataProvider?.data as Data? else { return }
        var hasher = SHA256()
        hasher.update(data: data)
        withUnsafeBytes(of: (cg.width, cg.height, cursor.hotSpot.x, cursor.hotSpot.y, image.size.width, image.size.height)) {
            hasher.update(bufferPointer: $0)
        }
        let id = hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        guard id != lastID else { return }
        lastID = id
        if !saved.contains(id) {
            saved.insert(id)
            let rep = NSBitmapImageRep(cgImage: cg)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: directory.appendingPathComponent("\(id).png"))
            }
        }
        changes.append(Change(host: host, id: id, hotspot: cursor.hotSpot, size: image.size))
    }

    func cursorEvents(origin: Double, duration: Double, scale: Double) -> [CursorEvent] {
        var out: [CursorEvent] = []
        for (i, c) in changes.enumerated() {
            var t = c.host - origin
            if t < 0 {
                // Keep the shape that was active at t = 0.
                if i + 1 < changes.count, changes[i + 1].host - origin <= 0 { continue }
                t = 0
            }
            guard t <= duration else { break }
            out.append(CursorEvent(t: t, id: c.id, hotspotX: Double(c.hotspot.x) * scale, hotspotY: Double(c.hotspot.y) * scale,
                                   w: Double(c.size.width) * scale, h: Double(c.size.height) * scale))
        }
        return out
    }
}
