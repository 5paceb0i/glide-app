import AppKit
import CoreText
import Metal

/// Draws a caption: centred text (wrapped to `maxWidth`) in a solid rounded box, like video-player
/// subtitles. With `spoken`, the words after it are dimmed (they light up as they are said).
/// Same texture format as `KeystrokeImage` (premultiplied BGRA, sRGB-encoded; texture pixels are
/// output pixels).
enum CaptionImage {
    struct Style {
        var text: CGColor, upcoming: CGColor, box: CGColor, shadow: CGColor

        static let dark = Style(text: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                                upcoming: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5),
                                box: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
                                shadow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18))
        static let light = Style(text: CGColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1),
                                 upcoming: CGColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 0.4),
                                 box: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                                 shadow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.14))
    }

    /// Padding around the box (room for its shadow), as a multiple of the font size.
    static let shadowPad = 0.4

    static func makeTexture(words: [String], spoken: Int?, fontPx: Double, maxWidth: Double, light: Bool,
                            device: MTLDevice) -> MTLTexture? {
        guard !words.isEmpty else { return nil }
        let fs = CGFloat(max(fontPx, 8))
        let style = light ? Style.light : Style.dark
        let font = NSFont.systemFont(ofSize: fs, weight: .medium) as CTFont

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        para.lineHeightMultiple = 1.05
        let text = NSMutableAttributedString()
        for (i, w) in words.enumerated() {
            let color = spoken.map { i > $0 } == true ? style.upcoming : style.text
            text.append(NSAttributedString(string: (i == 0 ? "" : " ") + w, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTKernAttributeName as String): -0.005 * fs,
                .paragraphStyle: para,
            ]))
        }

        let padX = (fs * 0.55).rounded(), padY = (fs * 0.3).rounded(), shadow = (fs * CGFloat(shadowPad)).rounded()
        let setter = CTFramesetterCreateWithAttributedString(text)
        let limit = CGSize(width: max(CGFloat(maxWidth) - 2 * (padX + shadow), fs * 4), height: .greatestFiniteMagnitude)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, limit, nil)
        let textW = ceil(fit.width), textH = ceil(fit.height)
        let pill = CGRect(x: shadow, y: shadow, width: textW + 2 * padX, height: textH + 2 * padY)
        let W = Int(pill.width + 2 * shadow), H = Int(pill.height + 2 * shadow)

        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        let radius = min(fs * 0.32, pill.height / 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -fs * 0.05), blur: fs * 0.3, color: style.shadow)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(style.box)
        ctx.fillPath()
        ctx.restoreGState()

        // Lay out in a slightly wider box than suggested so rounding never re-wraps a line.
        let box = CGRect(x: pill.minX + padX - 1, y: pill.minY + padY, width: textW + 2, height: textH)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
        CTFrameDraw(frame, ctx)

        guard let data = ctx.data else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        td.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 4)
        return tex
    }
}
