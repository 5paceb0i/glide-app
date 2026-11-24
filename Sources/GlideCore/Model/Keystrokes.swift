import CoreGraphics
import Foundation

/// Keystroke labels ("⌘C", "⇧⌘Z", "↩") and the on-screen overlay timeline.
///
/// Privacy: only shortcuts (⌘ / ⌃ / ⌥ combinations) and named keys (return, escape, arrows, …) get
/// a label. Plain typing — letters, digits, punctuation, space, with or without ⇧ — is never stored.
public enum Keystrokes {
    // Virtual key codes (Carbon kVK_*).
    static let named: [Int64: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
    static let space: Int64 = 49

    /// The label for a key press, or nil if it is plain typing (not stored).
    /// - Parameters:
    ///   - keyCode: virtual key code.
    ///   - flags: modifier flags at the time of the press.
    ///   - baseCharacter: the key's character on the current layout *without* modifiers ("c" for ⌘C).
    public static func label(keyCode: Int64, flags: CGEventFlags, baseCharacter: String?) -> String? {
        let cmd = flags.contains(.maskCommand), ctrl = flags.contains(.maskControl)
        let opt = flags.contains(.maskAlternate), shift = flags.contains(.maskShift)
        let isShortcut = cmd || ctrl || opt
        let key: String
        if let n = named[keyCode] {
            key = n
        } else if keyCode == space {
            guard isShortcut else { return nil }
            key = "Space"
        } else {
            guard isShortcut, let c = baseCharacter?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty,
                  c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            key = c.uppercased()
        }
        var mods = ""
        if ctrl { mods += "⌃" }
        if opt { mods += "⌥" }
        if shift { mods += "⇧" }
        if cmd { mods += "⌘" }
        return mods + key
    }

    /// True for labels with a ⌘ / ⌃ / ⌥ modifier (vs. a bare named key like "↩").
    public static func isShortcut(_ label: String) -> Bool {
        label.contains("⌘") || label.contains("⌃") || label.contains("⌥")
    }

    /// One pill on screen.
    public struct Item: Equatable {
        public var start: Double   // recording time
        public var end: Double     // recording time (fade-out finished)
        public var label: String   // including a repeat count, e.g. "⌘Z ×3"
        /// Replaced by the next key: disappears at `end` without fading out.
        public var cut = false
    }

    /// Output seconds a pill stays fully visible after the last press, and the fades.
    public static let hold = 1.1
    public static let fadeIn = 0.12
    public static let fadeOut = 0.3

    /// The overlay's pills. `shortcutsOnly` hides bare named keys. Presses of the same label within
    /// the hold time count up ("⌘Z ×3"); a different key replaces the current pill.
    public static func items(keys: [KeyEvent], shortcutsOnly: Bool, speed: Double) -> [Item] {
        let life = (hold + fadeOut) * speed
        var out: [Item] = []
        var count = 0
        for k in keys {
            guard let label = k.label, !shortcutsOnly || isShortcut(label) else { continue }
            if var last = out.last {
                let base = last.label.components(separatedBy: " ×").first ?? last.label
                if base == label && k.t < last.end - fadeOut * speed {
                    count += 1
                    last.label = "\(label) ×\(count)"
                    last.end = k.t + life
                    out[out.count - 1] = last
                    continue
                }
                // A new key cuts the previous pill short.
                if last.end > k.t {
                    out[out.count - 1].end = k.t
                    out[out.count - 1].cut = true
                }
            }
            count = 1
            out.append(Item(start: k.t, end: k.t + life, label: label))
        }
        return out
    }

    /// The pill visible at recording time `t` and its opacity / pop scale.
    public static func state(at t: Double, items: [Item], speed: Double) -> (label: String, alpha: Double, scale: Double)? {
        // Items are in time order and don't overlap.
        var lo = 0, hi = items.count - 1, found: Item?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if items[mid].start <= t { found = items[mid]; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let it = found, t < it.end else { return nil }
        let age = (t - it.start) / speed, left = (it.end - t) / speed
        let fin = min(age / fadeIn, 1), fout = it.cut ? 1 : min(left / fadeOut, 1)
        let alpha = max(0, min(fin, fout))
        // Pop in: 0.9 → 1 with a slight overshoot (ease-out-back).
        let p = min(age / 0.22, 1), c1 = 1.70158, c3 = c1 + 1
        let back = 1 + c3 * pow(p - 1, 3) + c1 * pow(p - 1, 2)
        return (it.label, alpha, 0.9 + 0.1 * back)
    }
}
