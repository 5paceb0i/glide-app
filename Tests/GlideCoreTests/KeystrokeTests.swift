import CoreGraphics
import XCTest
@testable import GlideCore

final class KeystrokeTests: XCTestCase {
    func testLabels() {
        XCTAssertEqual(Keystrokes.label(keyCode: 8, flags: .maskCommand, baseCharacter: "c"), "⌘C")
        XCTAssertEqual(Keystrokes.label(keyCode: 6, flags: [.maskCommand, .maskShift], baseCharacter: "z"), "⇧⌘Z")
        XCTAssertEqual(Keystrokes.label(keyCode: 8, flags: [.maskControl, .maskAlternate, .maskCommand], baseCharacter: "c"), "⌃⌥⌘C")
        XCTAssertEqual(Keystrokes.label(keyCode: 36, flags: [], baseCharacter: "\r"), "↩")
        XCTAssertEqual(Keystrokes.label(keyCode: 49, flags: .maskCommand, baseCharacter: " "), "⌘Space")
        XCTAssertEqual(Keystrokes.label(keyCode: 123, flags: .maskAlternate, baseCharacter: nil), "⌥←")
    }

    func testPlainTypingIsNeverLabelled() {
        XCTAssertNil(Keystrokes.label(keyCode: 0, flags: [], baseCharacter: "a"))
        XCTAssertNil(Keystrokes.label(keyCode: 0, flags: .maskShift, baseCharacter: "a"))       // capital letter
        XCTAssertNil(Keystrokes.label(keyCode: 49, flags: [], baseCharacter: " "))              // space
        XCTAssertNil(Keystrokes.label(keyCode: 18, flags: .maskShift, baseCharacter: "1"))      // "!"
    }

    func testRepeatsCountUpAndNewKeysReplace() {
        let keys = [KeyEvent(t: 1, kind: "modifierCombo", label: "⌘Z"), KeyEvent(t: 1.3, kind: "modifierCombo", label: "⌘Z"),
                    KeyEvent(t: 1.6, kind: "modifierCombo", label: "⌘Z"), KeyEvent(t: 2.0, kind: "modifierCombo", label: "⌘S"),
                    KeyEvent(t: 2.5, kind: "enter", label: "↩"), KeyEvent(t: 2.6, kind: "char")]
        let items = Keystrokes.items(keys: keys, shortcutsOnly: true, speed: 1)
        XCTAssertEqual(items.map(\.label), ["⌘Z ×3", "⌘S"])
        XCTAssertEqual(items[0].end, 2.0, accuracy: 1e-9)
        XCTAssertTrue(items[0].cut)
        // Replaced pills switch instantly; the last one fades out after the hold.
        XCTAssertEqual(Keystrokes.state(at: 1.99, items: items, speed: 1)?.alpha ?? 0, 1, accuracy: 1e-6)
        XCTAssertEqual(Keystrokes.state(at: 2.5, items: items, speed: 1)?.label, "⌘S")
        XCTAssertNil(Keystrokes.state(at: 2.0 + Keystrokes.hold + Keystrokes.fadeOut + 0.01, items: items, speed: 1))
        XCTAssertEqual(Keystrokes.items(keys: keys, shortcutsOnly: false, speed: 1).map(\.label), ["⌘Z ×3", "⌘S", "↩"])
    }

    func testDurationsAreInOutputTime() {
        let items = Keystrokes.items(keys: [KeyEvent(t: 0, kind: "modifierCombo", label: "⌘C")], shortcutsOnly: true, speed: 2)
        XCTAssertEqual(items[0].end, (Keystrokes.hold + Keystrokes.fadeOut) * 2, accuracy: 1e-9)
    }

    func testKeycapSplit() {
        let p = KeystrokeImage.parts("⇧⌘Z ×3")
        XCTAssertEqual(p.caps, ["⇧", "⌘", "Z"])
        XCTAssertEqual(p.suffix, "×3")
        XCTAssertEqual(KeystrokeImage.parts("⌘Space").caps, ["⌘", "Space"])
    }
}
