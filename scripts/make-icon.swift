// Draws Glide's app icon (soft 3D, glassy) and writes the AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift <out-dir>   (writes icon_1024.png and the iconset there)
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : ".")

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
}

/// Apple-style continuous-corner squircle (approximated with a superellipse, n = 5).
func squircle(_ r: CGRect) -> CGPath {
    let p = CGMutablePath()
    let n: CGFloat = 4.2, steps = 600
    let cx = r.midX, cy = r.midY, a = r.width / 2, b = r.height / 2
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

func draw(_ ctx: CGContext) {
    // Coordinates: origin bottom-left (CG). Icon body per macOS template: 824 pt inside 1024.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = squircle(body)

    // 1. Drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.35))
    ctx.addPath(tile); ctx.setFillColor(rgb(0x3A1C9E)); ctx.fillPath()
    ctx.restoreGState()

    // 2. Base: deep violet diagonal + soft glows (mesh-like, matching Glide's backgrounds).
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x8A63FF), rgb(0x5B34E0), rgb(0x2E1585)], [0, 0.5, 1]),
                           start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    func glow(_ c: UInt32, _ a: CGFloat, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        ctx.drawRadialGradient(gradient([rgb(c, a), rgb(c, a * 0.45), rgb(c, 0)], [0, 0.45, 1]),
                               startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }
    glow(0xFF6FB5, 0.75, 860, 170, 520)   // pink, bottom right
    glow(0x56C8FF, 0.45, 170, 880, 460)   // blue, top left
    glow(0xB38CFF, 0.35, 512, 512, 380)   // lift in the middle

    // 3. Glass: a soft sheen fading down from the top (no hard edge), and a gentle shade at the
    // bottom so the tile reads as a slab.
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.26), rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0)], [0, 0.35, 0.62]),
                           start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    ctx.drawLinearGradient(gradient([rgb(0x12063A, 0), rgb(0x12063A, 0.28)], [0, 1]),
                           start: CGPoint(x: 512, y: body.minY + 240), end: CGPoint(x: 512, y: body.minY), options: [])
    ctx.restoreGState()

    // Rim light: bright at the top, fading down; darker at the bottom (thickness / 3D).
    ctx.saveGState()
    ctx.addPath(tile); ctx.setLineWidth(6); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.75), rgb(0xFFFFFF, 0.12), rgb(0x1A0B50, 0.5)], [0, 0.45, 1]),
                           start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.minY), options: [])
    ctx.restoreGState()

    // 4. Frosted glass lens in the middle.
    let lensR: CGFloat = 250
    let lc = CGPoint(x: 500, y: 520)
    let lens = CGRect(x: lc.x - lensR, y: lc.y - lensR, width: 2 * lensR, height: 2 * lensR)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0x14063F, 0.45))
    ctx.addEllipse(in: lens); ctx.setFillColor(rgb(0xFFFFFF, 0.10)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: lens); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.30), rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0.16)], [0, 0.6, 1]),
                           start: CGPoint(x: lens.minX, y: lens.maxY), end: CGPoint(x: lens.maxX, y: lens.minY), options: [])
    // Highlight crescent (top-left).
    let cres = CGMutablePath()
    cres.addEllipse(in: lens.insetBy(dx: 18, dy: 18))
    ctx.addPath(cres); ctx.clip()
    ctx.drawRadialGradient(gradient([rgb(0xFFFFFF, 0.35), rgb(0xFFFFFF, 0)], [0, 1]),
                           startCenter: CGPoint(x: lc.x - 120, y: lc.y + 150), startRadius: 0,
                           endCenter: CGPoint(x: lc.x - 120, y: lc.y + 150), endRadius: 230, options: [])
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: lens.insetBy(dx: 2, dy: 2)); ctx.setLineWidth(4); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.85), rgb(0xFFFFFF, 0.15), rgb(0xFFFFFF, 0.45)], [0, 0.55, 1]),
                           start: CGPoint(x: lens.minX, y: lens.maxY), end: CGPoint(x: lens.maxX, y: lens.minY), options: [])
    ctx.restoreGState()

    // 5. Motion streaks behind the cursor (it glides in from the lower left).
    let tip = CGPoint(x: 470, y: 660)
    let dir = CGVector(dx: -0.62, dy: -0.78) // towards lower-left
    for (i, (len, w, a)) in [(CGFloat(200), CGFloat(16), CGFloat(0.5)), (240, 16, 0.62), (170, 14, 0.4)].enumerated() {
        let off = CGFloat(i - 1) * 46
        let start = CGPoint(x: tip.x + 30 + -dir.dy * off * 0.9, y: tip.y - 205 + dir.dx * off * 0.9)
        let end = CGPoint(x: start.x + dir.dx * len, y: start.y + dir.dy * len)
        ctx.saveGState()
        let path = CGMutablePath()
        path.move(to: start); path.addLine(to: end)
        ctx.addPath(path); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.replacePathWithStrokedPath(); ctx.clip()
        ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, a), rgb(0xFFFFFF, 0)], [0, 1]), start: start, end: end, options: [])
        ctx.restoreGState()
    }

    // 6. The cursor: classic macOS arrow, white glass with a soft shadow.
    let u: CGFloat = 9.2
    let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 32), (7.6, 24.6), (12.6, 36.4), (17.8, 34.2), (12.8, 22.6), (23.2, 22.6)]
    let arrow = CGMutablePath()
    for (i, p) in pts.enumerated() {
        let q = CGPoint(x: tip.x + p.0 * u, y: tip.y - p.1 * u)
        if i == 0 { arrow.move(to: q) } else { arrow.addLine(to: q) }
    }
    arrow.closeSubpath()
    // One silhouette with softly rounded corners (arrow ∪ its rounded outline).
    let silhouette = arrow.union(arrow.copy(strokingWithWidth: 12, lineCap: .round, lineJoin: .round, miterLimit: 1))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 6, height: -16), blur: 26, color: rgb(0x14063F, 0.5))
    ctx.addPath(silhouette); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(silhouette); ctx.clip()
    let ab = arrow.boundingBoxOfPath
    ctx.drawLinearGradient(gradient([rgb(0xFFFFFF), rgb(0xF1ECFF), rgb(0xD9CCFF)], [0, 0.6, 1]),
                           start: CGPoint(x: ab.minX, y: ab.maxY), end: CGPoint(x: ab.maxX, y: ab.minY), options: [])
    ctx.restoreGState()

    // 7. Red glass record dot (top right of the lens).
    let dc = CGPoint(x: 712, y: 712), dr: CGFloat = 62
    let dot = CGRect(x: dc.x - dr, y: dc.y - dr, width: 2 * dr, height: 2 * dr)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0x7A0F2E, 0.55))
    ctx.addEllipse(in: dot); ctx.setFillColor(rgb(0xF2455A)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addEllipse(in: dot); ctx.clip()
    ctx.drawRadialGradient(gradient([rgb(0xFF8A96), rgb(0xF2455A), rgb(0xB81D3A)], [0, 0.55, 1]),
                           startCenter: CGPoint(x: dc.x - 18, y: dc.y + 22), startRadius: 0,
                           endCenter: dc, endRadius: dr, options: [])
    ctx.addEllipse(in: CGRect(x: dc.x - 38, y: dc.y + 10, width: 60, height: 38))
    ctx.setFillColor(rgb(0xFFFFFF, 0.45)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addEllipse(in: dot.insetBy(dx: 1.5, dy: 1.5))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.35)); ctx.setLineWidth(3); ctx.strokePath()
}

func render(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / S, y: CGFloat(size) / S)
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try render(size: 1024).write(to: outDir.appendingPathComponent("icon_1024.png"))

// AppIcon.appiconset for the asset catalog.
let set = outDir.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = pt * scale
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try render(size: px).write(to: set.appendingPathComponent(name))
        images.append(["size": "\(pt)x\(pt)", "idiom": "mac", "filename": name, "scale": "\(scale)x"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: set.appendingPathComponent("Contents.json"))
print("wrote \(outDir.path)")
