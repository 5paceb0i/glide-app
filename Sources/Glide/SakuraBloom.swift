import SwiftUI

/// A small pixel-art sakura (cherry blossom) that opens from a bud as the export progresses.
/// Transparent: only the flower is drawn. Rasterised on a 2-pt grid, animated in steps.
struct SakuraBloom: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: reduceMotion)) { tl in
            let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: false) { ctx, size in
                // Starts as a visible bud; fully open at 100 %.
                let bloom = 0.06 + 0.94 * min(max(progress, 0), 1)
                Self.draw(&ctx, size: size, bloom: bloom, t: t)
            }
        }
        .frame(width: 104, height: 104)
        .accessibilityHidden(true)
    }

    // MARK: Palette

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    private static let outline = rgb(0xC8487E)
    private static let crease = rgb(0xE77FA6)
    private static let petalBase = rgb(0xEE6F9E)
    private static let petalMid = rgb(0xF9A8C5)
    private static let petalLight = rgb(0xFFD6E4)
    private static let petalEdge = rgb(0xFFEEF4)
    private static let filament = rgb(0xD9467E)
    private static let anther = rgb(0xFFC94D)
    private static let sepal = rgb(0x6DAE5B)
    private static let sepalDark = rgb(0x46833F)

    // MARK: Drawing

    /// `bloom` 0 = closed bud, 1 = fully open.
    static func draw(_ ctx: inout GraphicsContext, size: CGSize, bloom: Double, t: Double) {
        let px: CGFloat = 2
        let n = Int(min(size.width, size.height) / px) // grid is n × n
        let c = Double(n) / 2
        let step = (t * 10).rounded(.down) / 10
        let s = bloom * bloom * (3 - 2 * bloom) // smoothstep
        let sway = sin(step * 1.3) * 0.06 // radians
        let breathe = 1 + 0.025 * sin(step * 2.1)

        // Petals: five ellipses around the centre. Closed, they bunch upwards into a bud.
        let spread = 0.1 + 0.9 * s
        let length = (0.32 + 0.5 * s) * breathe, width = 0.2 + 0.2 * s
        let dist = length * (0.5 - 0.1 * (1 - s))
        // Five petals spread symmetrically around "up"; closed, they bunch into a bud.
        let gap: Double = 2 * Double.pi / 5 * spread
        let centred: [Double] = (0..<5).map { (k: Int) -> Double in -Double.pi / 2 + sway + (Double(k) - 2) * gap }

        /// Which petal covers unit point p (nil = none), and how far out along it (0…1).
        func petal(at p: (x: Double, y: Double)) -> (index: Int, along: Double, side: Double)? {
            var best: (Int, Double, Double, Double)? // index, along, side, depth (higher = on top)
            for (k, a) in centred.enumerated() {
                let dx = cos(a), dy = sin(a)
                let u = p.x * dx + p.y * dy, v = -p.x * dy + p.y * dx
                let eu = (u - dist) / (length / 2), ev = v / width
                guard eu * eu + ev * ev <= 1, u > -0.05 else { continue }
                // Notch at the tip once it opens: sakura petals are split at the end.
                let tip = dist + length / 2
                let notch = 0.13 * s
                if s > 0.35, u > tip - notch, abs(v) < (u - (tip - notch)) * 0.85 { continue }
                let depth = closedOrder(k)
                if best == nil || depth > best!.3 { best = (k, max(u, 0) / tip, v / width, depth) }
            }
            return best.map { ($0.0, $0.1, $0.2) }
        }
        /// While closed, the middle petal sits in front; open, the order barely matters.
        func closedOrder(_ k: Int) -> Double { -abs(Double(k) - 2) }

        func cell(_ x: Int, _ y: Int, _ col: Color) {
            ctx.fill(Path(CGRect(x: CGFloat(x) * px, y: CGFloat(y) * px, width: px, height: px)), with: .color(col))
        }
        func unit(_ x: Int, _ y: Int) -> (x: Double, y: Double) {
            // The flower sits slightly low so the bud (pointing up) is centred.
            ((Double(x) + 0.5 - c) / (c * 0.92), (Double(y) + 0.5 - c - c * 0.12 * (1 - s)) / (c * 0.92))
        }

        var grid = [[(index: Int, along: Double, side: Double)?]](repeating: Array(repeating: nil, count: n), count: n)
        for y in 0..<n { for x in 0..<n { grid[y][x] = petal(at: unit(x, y)) } }

        // Sepals (green, under the bud), fading out as it opens.
        if s < 0.75 {
            let k = 1 - s / 0.75
            for y in 0..<n {
                for x in 0..<n where grid[y][x] == nil {
                    let p = unit(x, y)
                    let u = p.y - 0.02, v = p.x
                    let l = 0.3 * k + 0.05
                    if u > 0, u < l, abs(v) < (l - u) * 1.1 + 0.02 { cell(x, y, u > l * 0.5 ? sepalDark : sepal) }
                }
            }
        }

        // Petals with an outline, a crease between neighbouring petals, and pink → white shading.
        for y in 0..<n {
            for x in 0..<n {
                guard let g = grid[y][x] else {
                    let ns = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                    if ns.contains(where: { $0.0 >= 0 && $0.0 < n && $0.1 >= 0 && $0.1 < n && grid[$0.1][$0.0] != nil }) {
                        cell(x, y, outline)
                    }
                    continue
                }
                let ns = [(x + 1, y), (x, y + 1)]
                let edgeToOther = ns.contains { $0.0 < n && $0.1 < n && grid[$0.1][$0.0].map { $0.index != g.index } ?? false }
                let col: Color
                if edgeToOther && s > 0.3 { col = crease }
                else if g.along < 0.28 { col = petalBase }
                else if g.along < 0.5 { col = petalMid }
                else if g.along < 0.82 || abs(g.side) > 0.75 { col = petalLight }
                else { col = petalEdge }
                cell(x, y, col)
            }
        }

        // Stamens: filaments with yellow anthers, appearing as it opens.
        if s > 0.5 {
            let k = min((s - 0.5) / 0.4, 1)
            let r0 = 0.1, r1 = 0.1 + 0.24 * k
            for i in 0..<10 {
                let a = Double(i) * 2 * .pi / 10 + .pi / 10 + sway
                var last: (Int, Int)?
                for r in stride(from: r0, through: r1, by: 0.02) {
                    let x = Int((c + cos(a) * r * c * 0.92).rounded(.down)), y = Int((c + sin(a) * r * c * 0.92).rounded(.down))
                    cell(x, y, filament)
                    last = (x, y)
                }
                if let (x, y) = last, k > 0.4 { cell(x, y, anther) }
            }
            // A small deep-pink centre the filaments grow from.
            for y in 0..<n {
                for x in 0..<n {
                    let dx = Double(x) + 0.5 - c, dy = Double(y) + 0.5 - c
                    if dx * dx + dy * dy <= pow(0.085 * c * 0.92, 2) { cell(x, y, filament) }
                    else if dx * dx + dy * dy <= pow(0.12 * c * 0.92, 2) { cell(x, y, petalBase) }
                }
            }
        }
    }
}
