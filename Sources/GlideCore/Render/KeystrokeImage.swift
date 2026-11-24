import AppKit
import CoreText
import Metal

/// Draws key presses as realistic Mac keycaps (Magic Keyboard style): one key per keystroke part
/// ("⌘" "⇧" "Z"), each with a softly graded face, a darker skirt underneath and a drop shadow.
/// Modifier and named keys look like the real ones: wider, symbol top-right, name bottom-left.
/// Uploaded as a premultiplied BGRA texture holding sRGB-encoded values (the shader
/// un-premultiplies, then linearizes). Texture pixels are output pixels.
enum KeystrokeImage {
    static let modifierGlyphs: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]

    /// Splits "⇧⌘Z ×3" into keys ["⇧", "⌘", "Z"] and the repeat suffix "×3".
    static func parts(_ label: String) -> (caps: [String], suffix: String?) {
        let split = label.components(separatedBy: " ×")
        var caps: [String] = []
        var rest = Substring(split[0])
        while let f = rest.first, modifierGlyphs.contains(f) {
            caps.append(String(f))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { caps.append(String(rest)) }
        return (caps, split.count > 1 ? "×" + split[1] : nil)
    }

    /// How one key is labelled, like the printed legends on a Mac keyboard.
    struct Legend {
        var main: String? = nil        // centred (letters, arrows, F-keys)
        var mainScale = 1.0
        var corner: String? = nil      // symbol, top right
        var word: String? = nil        // name, bottom left
        var width = 1.0                // in key heights
    }

    static func legend(_ cap: String) -> Legend {
        switch cap {
        case "⌘": return Legend(corner: "⌘", word: "command", width: 1.55)
        case "⇧": return Legend(corner: "⇧", word: "shift", width: 1.55)
        case "⌥": return Legend(corner: "⌥", word: "option", width: 1.55)
        case "⌃": return Legend(corner: "⌃", word: "control", width: 1.55)
        case "↩": return Legend(corner: "↩", word: "return", width: 1.6)
        case "⌤": return Legend(corner: "⌤", word: "enter", width: 1.5)
        case "⌫": return Legend(corner: "⌫", word: "delete", width: 1.55)
        case "⌦": return Legend(corner: "⌦", word: "delete", width: 1.55)
        case "⇥": return Legend(corner: "⇥", word: "tab", width: 1.4)
        case "⎋": return Legend(word: "esc", width: 1.25)
        case "Space": return Legend(word: "space", width: 3.2)
        case "←", "→", "↑", "↓", "↖", "↘", "⇞", "⇟": return Legend(main: cap, mainScale: 0.75)
        default:
            if cap.count > 1 { return Legend(main: cap, mainScale: 0.55, width: 1.1) } // F1…F12
            return Legend(main: cap)
        }
    }

    struct Palette {
        var faceTop: CGColor, faceBottom: CGColor, skirt: CGColor, rim: CGColor, highlight: CGColor
        var legend: CGColor, shadow: CGColor

        static let light = Palette(
            faceTop: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            faceBottom: CGColor(srgbRed: 0.93, green: 0.93, blue: 0.945, alpha: 1),
            skirt: CGColor(srgbRed: 0.74, green: 0.74, blue: 0.77, alpha: 1),
            rim: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14),
            highlight: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9),
            legend: CGColor(srgbRed: 0.24, green: 0.24, blue: 0.27, alpha: 1),
            shadow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))
        static let dark = Palette(
            faceTop: CGColor(srgbRed: 0.27, green: 0.27, blue: 0.29, alpha: 1),
            faceBottom: CGColor(srgbRed: 0.2, green: 0.2, blue: 0.22, alpha: 1),
            skirt: CGColor(srgbRed: 0.09, green: 0.09, blue: 0.1, alpha: 1),
            rim: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5),
            highlight: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
            legend: CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1),
            shadow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5))
    }

    /// `fontPx` is the size of a letter legend; a key is ~2.3× as tall.
    static func makeTexture(label: String, fontPx: Double, light: Bool, device: MTLDevice) -> MTLTexture? {
        let fs = CGFloat(max(fontPx, 6))
        let (caps, suffix) = parts(label)
        guard !caps.isEmpty else { return nil }
        let pal = light ? Palette.light : Palette.dark
        let legends = caps.map(legend)

        let keyH = (fs * 2.3).rounded()
        let gap = (fs * 0.4).rounded()
        let widths = legends.map { ($0.width * keyH).rounded() }
        let suffixLine = suffix.map { line($0, font(fs * 0.62, .medium), CGColor(gray: 1, alpha: 0.95)) }
        let suffixW = suffixLine.map { $0.width + fs * 0.9 } ?? 0
        let contentW = widths.reduce(0, +) + gap * CGFloat(caps.count - 1) + (suffixLine == nil ? 0 : gap + suffixW)
        let pad = (fs * 0.9).rounded() // room for shadows
        let W = Int(contentW + 2 * pad), H = Int(keyH + 2 * pad)

        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        var x = pad
        for (i, lg) in legends.enumerated() {
            drawKey(ctx, rect: CGRect(x: x, y: pad, width: widths[i], height: keyH), legend: lg, fs: fs, pal: pal)
            x += widths[i] + gap
        }
        if let sl = suffixLine {
            // Small dark capsule with the repeat count.
            let h = fs * 1.35
            let r = CGRect(x: x, y: pad + (keyH - h) / 2, width: suffixW, height: h)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -fs * 0.08), blur: fs * 0.4, color: CGColor(gray: 0, alpha: 0.35))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 0.85))
            ctx.fillPath()
            ctx.restoreGState()
            draw(sl, in: ctx, at: CGPoint(x: r.midX - sl.width / 2, y: r.midY), centeredVertically: true)
        }

        guard let data = ctx.data else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        td.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        // Bitmap memory starts with the top row, which is what the texture expects.
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 4)
        return tex
    }

    // MARK: - Drawing

    private static func drawKey(_ ctx: CGContext, rect: CGRect, legend: Legend, fs: CGFloat, pal: Palette) {
        let r = rect.height * 0.15
        let skirtH = (rect.height * 0.075).rounded()
        let keyPath = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        // Drop shadow (soft) and contact shadow (tight), then the skirt (the key's lower edge).
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -fs * 0.35), blur: fs * 1.1, color: pal.shadow)
        ctx.addPath(keyPath)
        ctx.setFillColor(pal.skirt)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -fs * 0.06), blur: fs * 0.15, color: pal.shadow.copy(alpha: 0.5)!)
        ctx.addPath(keyPath)
        ctx.setFillColor(pal.skirt)
        ctx.fillPath()
        ctx.restoreGState()

        // Face: inset from the sides a little, sitting on the skirt.
        let inset = max(1, rect.height * 0.02)
        let face = CGRect(x: rect.minX + inset, y: rect.minY + skirtH, width: rect.width - 2 * inset, height: rect.height - skirtH - inset)
        let facePath = CGPath(roundedRect: face, cornerWidth: r * 0.9, cornerHeight: r * 0.9, transform: nil)
        ctx.saveGState()
        ctx.addPath(facePath)
        ctx.clip()
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [pal.faceTop, pal.faceBottom] as CFArray,
                              locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: face.midX, y: face.maxY), end: CGPoint(x: face.midX, y: face.minY), options: [])
        }
        ctx.restoreGState()
        // Top highlight and rim.
        ctx.saveGState()
        ctx.addPath(facePath)
        ctx.clip()
        ctx.setStrokeColor(pal.highlight)
        ctx.setLineWidth(max(1, fs * 0.07))
        ctx.move(to: CGPoint(x: face.minX + r, y: face.maxY - 0.5))
        ctx.addLine(to: CGPoint(x: face.maxX - r, y: face.maxY - 0.5))
        ctx.strokePath()
        ctx.restoreGState()
        ctx.addPath(keyPath)
        ctx.setStrokeColor(pal.rim)
        ctx.setLineWidth(max(0.75, fs * 0.04))
        ctx.strokePath()

        // Legends.
        let m = fs * 0.42
        if let main = legend.main {
            let l = line(main, font(fs * 1.0 * legend.mainScale, .regular), pal.legend)
            draw(l, in: ctx, at: CGPoint(x: face.midX - l.width / 2, y: face.midY), centeredVertically: true)
        }
        if let corner = legend.corner {
            let l = line(corner, font(fs * 0.62, .regular), pal.legend)
            draw(l, in: ctx, at: CGPoint(x: face.maxX - m - l.width, y: face.maxY - m - l.ascent), centeredVertically: false)
        }
        if let word = legend.word {
            let l = line(word, font(fs * 0.5, .regular), pal.legend)
            draw(l, in: ctx, at: CGPoint(x: face.minX + m, y: face.minY + m * 0.8 + l.descent), centeredVertically: false)
        }
    }

    private struct Line {
        let ct: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    private static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> CTFont {
        NSFont.systemFont(ofSize: size, weight: weight) as CTFont
    }

    private static func line(_ s: String, _ f: CTFont, _ c: CGColor) -> Line {
        let attr = NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): f,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
        ])
        let l = CTLineCreateWithAttributedString(attr)
        var a: CGFloat = 0, d: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(l, &a, &d, nil))
        return Line(ct: l, width: w, ascent: a, descent: d)
    }

    /// Draws at `p` (baseline-left), or with the glyphs' visual centre at `p.y` if `centeredVertically`.
    private static func draw(_ l: Line, in ctx: CGContext, at p: CGPoint, centeredVertically: Bool) {
        var y = p.y
        if centeredVertically {
            let bounds = CTLineGetBoundsWithOptions(l.ct, .useGlyphPathBounds)
            y = p.y - (bounds.minY + bounds.height / 2)
        }
        ctx.textPosition = CGPoint(x: p.x, y: y)
        CTLineDraw(l.ct, ctx)
    }
}
