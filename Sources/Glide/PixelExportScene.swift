import SwiftUI

/// A small pixel-art scene shown while exporting: a paper plane glides over scrolling hills at
/// dusk. The plane crosses the scene as the export progresses. Drawn on a 4-pt pixel grid and
/// animated in steps (12 fps) for a retro feel.
struct PixelExportScene: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: false) { ctx, size in
                Self.draw(&ctx, size: size, t: t, progress: progress)
            }
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
        .accessibilityHidden(true)
    }

    // MARK: Palette

    private static func rgb(_ hex: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255).opacity(a)
    }

    private static let sky: [Color] = [0x140C2B, 0x1F1242, 0x2E1858, 0x47206E, 0x6B2A80, 0x9A3A84].map { rgb($0) }
    private static let sunTop = rgb(0xFFD66B), sunBottom = rgb(0xFF5C8A)
    private static let farHill = rgb(0x3A1F63), nearHill = rgb(0x1E1238), ground = rgb(0x150C28)
    private static let cloud = rgb(0xC9A6E8, 0.55)
    private static let star = rgb(0xFFF4D6), starDim = rgb(0xB9A6E0)

    // Paper plane, facing right. W = top, L = underside, D = fold.
    private static let plane = [
        "WW.........",
        ".WWWW......",
        ".WWWWWWW...",
        "..WWWWWWWWW",
        "..DLLLLWW..",
        "...LLL.....",
    ]
    private static let planeColors: [Character: Color] = ["W": rgb(0xFFFFFF), "L": rgb(0xD8CCF0), "D": rgb(0xA996D6)]

    private static let cloudShape = [
        "..XXX.....",
        ".XXXXXX.XX",
        "XXXXXXXXXXX",
    ]

    // MARK: Drawing

    private static func draw(_ ctx: inout GraphicsContext, size: CGSize, t: Double, progress: Double) {
        let px: CGFloat = 4
        let cols = Int((size.width / px).rounded(.up)), rows = Int((size.height / px).rounded(.up))
        func cell(_ x: Int, _ y: Int, _ c: Color) {
            ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px, height: px)), with: .color(c))
        }
        func column(_ x: Int, from y0: Int, to y1: Int, _ c: Color) {
            guard y1 > y0 else { return }
            ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y0) * px, width: px, height: CGFloat(y1 - y0) * px)), with: .color(c))
        }
        func span(_ x0: Int, _ x1: Int, _ y: Int, _ c: Color) {
            ctx.fill(Path(CGRect(x: CGFloat(x0) * px, y: CGFloat(y) * px, width: CGFloat(x1 - x0) * px, height: px)), with: .color(c))
        }
        let step = Int(t * 12) // animation frame
        let horizon = Int(Double(rows) * 0.7)

        // Sky: stepped bands with a dithered row between bands.
        for y in 0..<horizon {
            let f = Double(y) / Double(horizon) * Double(sky.count)
            let i = min(Int(f), sky.count - 1)
            span(0, cols, y, sky[i])
            if f - Double(i) > 0.8, i + 1 < sky.count {
                for x in stride(from: y % 2, to: cols, by: 2) { cell(x, y, sky[i + 1]) }
            }
        }

        // Stars, twinkling.
        for k in 0..<22 {
            let x = hash(k * 7 + 1) % cols, y = hash(k * 13 + 5) % max(horizon - 6, 1)
            let phase = sin(Double(step) * 0.35 + Double(k) * 1.7)
            if phase > 0.75 { cell(x, y, star) } else if phase > -0.4 { cell(x, y, starDim.opacity(0.7)) }
        }

        // Striped sun on the horizon.
        let sx = Int(Double(cols) * 0.72), r = 8, base = horizon - 2
        for y in (base - r)..<base {
            let dy = base - y
            if dy == 2 || dy == 4 { continue } // stripes near the horizon
            let half = Int((Double(r * r - (dy - 1) * (dy - 1))).squareRoot())
            let c = mix(sunTop, sunBottom, 1 - Double(dy) / Double(r))
            span(sx - half, sx + half, y, c)
        }

        // Clouds drifting slowly.
        for k in 0..<3 {
            let speed = 1 + k
            let width = cols + 14
            let x = ((hash(k * 31) % width) - step * speed / 6) %% width - 12
            let y = 3 + k * 4 + hash(k * 17) % 3
            for (dy, row) in cloudShape.enumerated() {
                for (dx, ch) in row.enumerated() where ch == "X" { cell(x + dx, y + dy, cloud) }
            }
        }

        // Far hills (slow) and near hills (fast): parallax.
        let far = step / 3, near = step
        for x in 0..<cols {
            let fx = Double(x + far)
            let fh = Int((1.6 + 1.1 * sin(fx * 0.16) + 0.9 * sin(fx * 0.053 + 1.3)).rounded())
            column(x, from: horizon - fh, to: rows, farHill)
        }
        for x in 0..<cols {
            let nx = Double(x + near)
            let nh = Int((1.2 + 1.0 * sin(nx * 0.27) + 0.7 * sin(nx * 0.11 + 2)).rounded())
            let top = horizon + 3 - nh
            column(x, from: top, to: horizon + 4, nearHill)
            column(x, from: max(top, horizon + 4), to: rows, ground)
        }

        // The plane: crosses the scene with progress, bobbing; a dotted trail behind it.
        let pw = plane[0].count
        let px0 = 2 + Int((Double(cols - pw - 4) * min(max(progress, 0), 1)).rounded())
        let bob = Int((sin(Double(step) * 0.5) * 1.4).rounded())
        let py0 = Int(Double(rows) * 0.28) + bob
        for k in 1...12 {
            let x = px0 - k * 2
            guard x >= 0 else { break }
            let y = py0 + 3 + Int((sin(Double(step - k * 2) * 0.5) * 1.4).rounded())
            cell(x, y, Color.white.opacity(0.55 * (1 - Double(k) / 13)))
        }
        for (dy, row) in plane.enumerated() {
            for (dx, ch) in row.enumerated() {
                if let c = planeColors[ch] { cell(px0 + dx, py0 + dy, c) }
            }
        }
    }

    private static func hash(_ n: Int) -> Int {
        var x = UInt32(truncatingIfNeeded: n &* 0x9E3779B1)
        x ^= x >> 15; x = x &* 0x85EBCA77; x ^= x >> 13
        return Int(x % 10_000)
    }

    private static func mix(_ a: Color, _ b: Color, _ f: Double) -> Color {
        let ra = NSColor(a).usingColorSpace(.sRGB) ?? .white, rb = NSColor(b).usingColorSpace(.sRGB) ?? .white
        return Color(red: ra.redComponent + (rb.redComponent - ra.redComponent) * f,
                     green: ra.greenComponent + (rb.greenComponent - ra.greenComponent) * f,
                     blue: ra.blueComponent + (rb.blueComponent - ra.blueComponent) * f)
    }
}

infix operator %%: MultiplicationPrecedence
/// Modulo that's always non-negative.
private func %% (a: Int, b: Int) -> Int { ((a % b) + b) % b }
