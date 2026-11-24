import AppKit
import CoreText
import Metal

/// Draws a keystroke pill ("⌘ ⇧ Z  ×3": one keycap per key on a rounded backing, with a soft
/// shadow) with CoreText, for upload as a premultiplied BGRA texture holding sRGB-encoded values
/// (the shader un-premultiplies, then linearizes). Texture pixels are output pixels.
enum KeystrokeImage {
    static let modifierGlyphs: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]

    /// Splits "⇧⌘Z ×3" into keycaps ["⇧", "⌘", "Z"] and the repeat suffix "×3".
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

    static func makeTexture(label: String, fontPx: Double, light: Bool, device: MTLDevice) -> MTLTexture? {
        let fs = CGFloat(max(fontPx, 6))
        let (caps, suffix) = parts(label)
        guard !caps.isEmpty else { return nil }
        let font = NSFont.systemFont(ofSize: fs, weight: .semibold) as CTFont
        let suffixFont = NSFont.systemFont(ofSize: fs * 0.85, weight: .medium) as CTFont
        let text = light ? CGColor(gray: 0.1, alpha: 1) : CGColor(gray: 1, alpha: 1)
        let muted = light ? CGColor(gray: 0.35, alpha: 1) : CGColor(gray: 1, alpha: 0.7)

        func line(_ s: String, _ f: CTFont, _ c: CGColor) -> (CTLine, CGFloat) {
            let attr = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): f,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
            ])
            let l = CTLineCreateWithAttributedString(attr)
            return (l, CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)))
        }

        let capH = fs * 1.75, capPadX = fs * 0.5, gap = fs * 0.32, pad = fs * 0.42
        let capLines = caps.map { line($0, font, text) }
        let capWs = capLines.map { max($0.1 + 2 * capPadX, capH) }
        let suffixLine = suffix.map { line($0, suffixFont, muted) }
        let contentW = capWs.reduce(0, +) + gap * CGFloat(caps.count - 1) + (suffixLine.map { gap * 1.4 + $0.1 } ?? 0)
        let pillW = contentW + 2 * pad, pillH = capH + 2 * pad
        let shadowPad = fs * 0.9
        let W = Int((pillW + 2 * shadowPad).rounded(.up)), H = Int((pillH + 2 * shadowPad).rounded(.up))

        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let pill = CGRect(x: shadowPad, y: shadowPad, width: pillW, height: pillH)
        let pillPath = CGPath(roundedRect: pill, cornerWidth: pillH * 0.3, cornerHeight: pillH * 0.3, transform: nil)

        // Backing with a soft drop shadow.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -fs * 0.18), blur: fs * 0.8, color: CGColor(gray: 0, alpha: light ? 0.25 : 0.45))
        ctx.addPath(pillPath)
        ctx.setFillColor(light ? CGColor(gray: 1, alpha: 0.96) : CGColor(srgbRed: 0.08, green: 0.08, blue: 0.1, alpha: 0.88))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(pillPath)
        ctx.setStrokeColor(light ? CGColor(gray: 0, alpha: 0.08) : CGColor(gray: 1, alpha: 0.12))
        ctx.setLineWidth(max(1, fs * 0.04))
        ctx.strokePath()

        // Keycaps.
        var x = pill.minX + pad
        let capY = pill.minY + pad
        for (i, (l, w)) in capLines.enumerated() {
            let cw = capWs[i]
            let cap = CGRect(x: x, y: capY, width: cw, height: capH)
            let r = capH * 0.24
            // Bottom edge (a slightly darker cap underneath) gives the key some depth.
            ctx.addPath(CGPath(roundedRect: cap, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.setFillColor(light ? CGColor(gray: 0, alpha: 0.12) : CGColor(gray: 0, alpha: 0.35))
            ctx.fillPath()
            let top = cap.insetBy(dx: 0, dy: 0).offsetBy(dx: 0, dy: fs * 0.08)
            let topRect = CGRect(x: top.minX, y: top.minY, width: top.width, height: top.height - fs * 0.08)
            ctx.addPath(CGPath(roundedRect: topRect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.setFillColor(light ? CGColor(gray: 0.95, alpha: 1) : CGColor(gray: 1, alpha: 0.14))
            ctx.fillPath()
            // Centered glyphs.
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTLineGetTypographicBounds(l, &ascent, &descent, nil)
            ctx.textPosition = CGPoint(x: x + (cw - w) / 2, y: topRect.midY - (ascent - descent) / 2)
            CTLineDraw(l, ctx)
            x += cw + gap
        }
        if let (l, _) = suffixLine {
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTLineGetTypographicBounds(l, &ascent, &descent, nil)
            ctx.textPosition = CGPoint(x: x - gap + gap * 1.4, y: pill.midY - (ascent - descent) / 2)
            CTLineDraw(l, ctx)
        }

        guard let data = ctx.data else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        td.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        // Bitmap memory starts with the top row, which is what the texture expects.
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 4)
        return tex
    }
}
