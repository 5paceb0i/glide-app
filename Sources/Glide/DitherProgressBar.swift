import SwiftUI

/// Export progress: a dithered fill that gets denser and brighter towards its leading edge,
/// a soft glow on that edge, and pixel embers rising from it.
struct DitherProgressBar: View {
    let progress: Double
    /// When the export finished: plays the short completion flourish from then on.
    var finishedAt: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    static let barHeight: CGFloat = 30
    /// Room drawn outside the bar: above for the embers, around it for the glow.
    static let rise: CGFloat = 64, side: CGFloat = 28, below: CGFloat = 40

    var body: some View {
        Color.clear
            .frame(height: Self.barHeight)
            .overlay(alignment: .bottom) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tl in
                    DitherCanvas(progress: min(max(progress, 0), 1),
                                 t: reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate,
                                 embers: !reduceMotion, dark: scheme == .dark,
                                 celebrate: reduceMotion ? nil : finishedAt.map { tl.date.timeIntervalSince($0) })
                }
                .frame(height: Self.rise + Self.barHeight + Self.below)
                .padding(.horizontal, -Self.side)
                .padding(.bottom, -Self.below)
                .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.4), value: progress)
            .accessibilityElement()
            .accessibilityLabel("Export progress")
            .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

private struct DitherCanvas: View, Animatable {
    var progress: Double
    let t: Double
    let embers: Bool
    let dark: Bool
    /// Seconds since the export finished, while the completion flourish plays.
    var celebrate: Double? = nil

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in draw(&ctx, size) }
    }

    // MARK: Palette

    private static func rgb(_ hex: UInt32, _ a: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: a)
    }
    private static func mix(_ a: UInt32, _ b: UInt32, _ k: Double) -> Color {
        func ch(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        let k = min(max(k, 0), 1)
        return Color(red: ch(a, 16) + (ch(b, 16) - ch(a, 16)) * k,
                     green: ch(a, 8) + (ch(b, 8) - ch(a, 8)) * k,
                     blue: ch(a, 0) + (ch(b, 0) - ch(a, 0)) * k)
    }
    private static let accent: UInt32 = 0x7C5CFF
    private static let violet: UInt32 = 0xA772FF
    private static let lavender: UInt32 = 0xD4C6FF
    private static let white: UInt32 = 0xFFFFFF

    /// 4 × 4 ordered-dither thresholds (0…15).
    private static let bayer: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    private static func hash(_ a: Double, _ b: Double, _ c: Double = 0) -> Double {
        let v = sin(a * 12.9898 + b * 78.233 + c * 37.719) * 43758.5453
        return v - v.rounded(.down)
    }

    // MARK: Drawing

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let S = DitherProgressBar.self
        let bar = CGRect(x: S.side, y: S.rise, width: size.width - 2 * S.side, height: S.barHeight)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous).path(in: bar)
        let edge = bar.minX + bar.width * progress
        let fill = edge - bar.minX
        let hi = dark ? Self.white : Self.accent // brightest colour, at the edge
        let mid = dark ? Self.lavender : Self.violet // midtones; lavender washes out on a light panel
        let pitch: CGFloat = 3, dot: CGFloat = 2

        // Track: faint panel with an even dot grid.
        ctx.fill(shape, with: .color(dark ? .white.opacity(0.03) : .black.opacity(0.035)))
        var track = ctx
        track.clip(to: shape)
        let cols = Int(bar.width / pitch), rows = Int(bar.height / pitch)
        let ox = bar.minX + (bar.width - CGFloat(cols) * pitch) / 2 + (pitch - dot) / 2
        let oy = bar.minY + (bar.height - CGFloat(rows) * pitch) / 2 + (pitch - dot) / 2
        let faint = dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
        var grid = Path()
        for r in 0..<rows {
            for c in 0..<cols {
                grid.addRect(CGRect(x: ox + CGFloat(c) * pitch + 0.5, y: oy + CGFloat(r) * pitch + 0.5, width: 1, height: 1))
            }
        }
        if fill <= 0.5 { track.fill(grid, with: .color(faint)) }

        if fill > 0.5 {
            // A soft gradient wash under the dots, brightening to the right.
            let wash = CGRect(x: bar.minX, y: bar.minY, width: fill, height: bar.height)
            track.fill(Path(wash), with: .linearGradient(
                Gradient(stops: [.init(color: Self.rgb(Self.accent, 0), location: 0),
                                 .init(color: Self.rgb(Self.accent, dark ? 0.16 : 0.12), location: 0.6),
                                 .init(color: Self.rgb(Self.violet, dark ? 0.42 : 0.3), location: 1)]),
                startPoint: CGPoint(x: wash.minX, y: 0), endPoint: CGPoint(x: wash.maxX, y: 0)))
            // A light, even tint over the whole filled part, then the grid on top of it all.
            track.fill(Path(wash), with: .color(Self.rgb(Self.violet, dark ? 0.1 : 0.09)))
            track.fill(grid, with: .color(faint))

            // Dithered dots: ordered dither near the edge (solid at it), dissolving into random,
            // flickering dither further back, with occasional sparks so the tail never looks empty.
            let drift = Int((t * 6).rounded(.down))
            let falloff = max(36, Double(bar.width) * 0.18)
            for c in 0..<cols {
                let x = ox + CGFloat(c) * pitch
                guard x + dot <= edge else { break }
                let d = Double(edge - (x + dot))
                let level = max(0.16, exp(-d / falloff))
                let col = d < 4 ? Self.rgb(hi)
                    : d < falloff * 0.5 ? Self.mix(mid, hi, 1 - d / (falloff * 0.5))
                    : Self.mix(Self.accent, mid, level * 1.6)
                // 0 at the edge → 1 well behind it: how random the pattern is.
                let w = min(max((d / falloff - 0.3) / 0.9, 0), 1)
                let randomness = w * w * (3 - 2 * w)
                var dots = Path()
                for r in 0..<rows {
                    let y = oy + CGFloat(r) * pitch
                    let cid = Double(c), rid = Double(r)
                    let phase = Self.hash(cid, rid, 11), rate = 0.5 + 1.6 * Self.hash(cid, rid, 12)
                    // Each cell re-rolls its random threshold at its own moment.
                    let slot = (t * rate + phase * 10).rounded(.down)
                    let ordered = (Self.bayer[r & 3][((c - drift) % 4 + 4) & 3] + 0.5) / 16
                    let th = ordered + (Self.hash(cid, rid, slot) - ordered) * randomness
                    if level > th {
                        if randomness < 0.05 {
                            dots.addRect(CGRect(x: x, y: y, width: dot, height: dot))
                        } else {
                            let twinkle = 0.7 + 0.3 * sin(t * rate * 3 + phase * 6.283)
                            track.fill(Path(CGRect(x: x, y: y, width: dot, height: dot)),
                                       with: .color(col.opacity((0.55 + 0.45 * level) * twinkle)))
                        }
                    } else if randomness > 0, Self.hash(cid, rid, 13) < 0.3 {
                        // Sparks: brief flashes on empty cells.
                        let flash = pow(max(0, sin(t * rate * 1.3 + phase * 40)), 20) * randomness
                        if flash > 0.04 {
                            track.fill(Path(CGRect(x: x, y: y, width: dot, height: dot)),
                                       with: .color(Self.rgb(Self.hash(cid, rid, 14) > 0.5 ? hi : mid, flash)))
                        }
                    }
                }
                track.fill(dots, with: .color(col.opacity(0.55 + 0.45 * level)))
            }

            // Leading edge: a bright line with a breathing glow that spills just past the bar.
            let pulse = 0.85 + 0.15 * sin(t * 3.2)
            var glow = ctx
            glow.addFilter(.blur(radius: 9))
            glow.fill(Path(ellipseIn: CGRect(x: edge - 28, y: bar.minY - 8, width: 38, height: bar.height + 16)),
                      with: .color(Self.rgb(Self.violet, (dark ? 0.55 : 0.4) * pulse)))
            var core = ctx
            core.addFilter(.blur(radius: 3))
            core.fill(Path(CGRect(x: edge - 4, y: bar.minY + 1, width: 4, height: bar.height - 2)),
                      with: .color(Self.rgb(dark ? Self.lavender : Self.accent, 0.9 * pulse)))
            track.fill(Path(CGRect(x: edge - 1.5, y: bar.minY, width: 1.5, height: bar.height)), with: .color(Self.rgb(hi)))
        }

        ctx.stroke(shape, with: .color(dark ? .white.opacity(0.1) : .black.opacity(0.1)), lineWidth: 1)

        if let e = celebrate, e >= 0 {
            drawFlourish(&ctx, &track, e: e, bar: bar, shape: shape, cols: cols, rows: rows, ox: ox, oy: oy,
                         pitch: pitch, dot: dot, hi: hi, mid: mid)
            return
        }

        // Embers: small pixels rising from the edge, drifting and fading.
        guard embers, progress > 0.005, progress < 0.999 else { return }
        for i in 0..<30 {
            let id = Double(i)
            let life = 0.9 + 0.7 * Self.hash(id, 1)
            let clock = t + Self.hash(id, 2) * life
            let cycle = (clock / life).rounded(.down)
            let u = (clock - cycle * life) / life // 0…1 through this ember's life
            let age = u * life
            let r = { (k: Double) in Self.hash(id, k, cycle) }
            let x0 = Double(edge) + (r(3) - 0.75) * 8
            let y0 = Double(bar.minY) + r(4) * Double(bar.height)
            let vy = 16 + 30 * r(5), vx = (r(6) - 0.35) * 16
            let x = x0 + vx * age + sin(age * 6 + id) * 1.5
            let y = y0 - vy * age - 6 * age * age
            let fade = min(u / 0.12, 1) * pow(1 - u, 1.4)
            let s: CGFloat = r(7) > 0.7 ? 2 : 1.5
            let tone = r(8)
            let col = tone > 0.6 ? Self.rgb(hi) : tone > 0.25 ? Self.rgb(mid) : Self.rgb(Self.violet)
            // Snap to a half-point grid so they read as pixels.
            let px = (x * 2).rounded() / 2, py = (y * 2).rounded() / 2
            ctx.fill(Path(CGRect(x: px, y: py, width: s, height: s)), with: .color(col.opacity(fade)))
        }
    }

    // MARK: Completion

    /// ~1.2 s: a bright sweep runs along the bar lighting every pixel, the whole bar glows, and a
    /// burst of pixels pops up out of it and falls away.
    private func drawFlourish(_ ctx: inout GraphicsContext, _ track: inout GraphicsContext, e: Double, bar: CGRect,
                              shape: Path, cols: Int, rows: Int, ox: CGFloat, oy: CGFloat,
                              pitch: CGFloat, dot: CGFloat, hi: UInt32, mid: UInt32) {
        let sweepTime = 0.42
        let k = min(e / sweepTime, 1)
        let sweep = 1 - pow(1 - k, 3) // ease-out
        let sx = bar.minX + bar.width * sweep
        let settle = e < sweepTime ? 1 : max(0, 1 - (e - sweepTime) / 0.75) // lit pixels fade back

        // Bar-wide glow, peaking as the sweep lands.
        let peak = exp(-pow((e - sweepTime) / 0.28, 2))
        var halo = ctx
        halo.addFilter(.blur(radius: 12))
        halo.fill(RoundedRectangle(cornerRadius: 10).path(in: bar.insetBy(dx: -4, dy: -4)),
                  with: .color(Self.rgb(Self.violet, (dark ? 0.5 : 0.35) * peak)))

        // Every pixel behind the sweep lights up, brightest right behind it.
        for c in 0..<cols {
            let x = ox + CGFloat(c) * pitch
            guard x + dot <= sx else { break }
            let behind = Double(sx - x) / Double(max(bar.width, 1))
            let heat = max(0, 1 - behind * 3) // 1 at the sweep, 0 a third of the bar back
            let col = Self.mix(mid, hi, 0.4 + 0.6 * heat)
            var dots = Path()
            for r in 0..<rows { dots.addRect(CGRect(x: x, y: oy + CGFloat(r) * pitch, width: dot, height: dot)) }
            track.fill(dots, with: .color(col.opacity((0.35 + 0.65 * heat) * settle)))
        }
        if k < 1 {
            var band = ctx
            band.addFilter(.blur(radius: 6))
            band.fill(Path(CGRect(x: sx - 10, y: bar.minY - 2, width: 14, height: bar.height + 4)),
                      with: .color(Self.rgb(dark ? Self.white : Self.violet, 0.8)))
        }

        // Burst: pixels thrown up from along the bar, arcing and fading.
        let g = 170.0
        for i in 0..<110 {
            let id = Double(i)
            let delay = sweepTime * 0.6 + Self.hash(id, 21) * 0.18
            let age = e - delay
            guard age > 0, age < 0.85 else { continue }
            let x0 = Double(bar.minX) + Self.hash(id, 22) * Double(bar.width)
            let y0 = Double(bar.minY) + Self.hash(id, 23) * Double(bar.height) * 0.6
            let vx = (Self.hash(id, 24) - 0.5) * 90
            let vy = -(50 + 85 * Self.hash(id, 25))
            let x = x0 + vx * age, y = y0 + vy * age + 0.5 * g * age * age
            let fade = pow(1 - age / 0.85, 1.2)
            let s: CGFloat = Self.hash(id, 26) > 0.75 ? 3 : 2
            let tone = Self.hash(id, 27)
            let col = tone > 0.55 ? Self.rgb(hi) : tone > 0.2 ? Self.rgb(mid) : Self.rgb(Self.violet)
            ctx.fill(Path(CGRect(x: (x * 2).rounded() / 2, y: (y * 2).rounded() / 2, width: s, height: s)),
                     with: .color(col.opacity(fade)))
        }
    }
}

/// The export percentage as a big, faint racing number: heavy, wide and slanted. Sits behind the
/// progress bar.
struct RaceNumber: View {
    /// A typeface for the number. `name == nil` is SF Pro, black and expanded.
    struct Style {
        var name: String?
        var size: CGFloat
        var skew: CGFloat // horizontal shear; 0 for faces that are already italic
        var drop: CGFloat = 0 // vertical nudge so the bar crosses the lower third of the digits

        static let sfExpanded = Style(name: nil, size: 76, skew: 0.22)
        static let futuraCondensed = Style(name: "Futura-CondensedExtraBold", size: 124, skew: 0.2, drop: 18)
        static let avenirCondensed = Style(name: "AvenirNextCondensed-HeavyItalic", size: 124, skew: 0, drop: 20)
        static let krungthep = Style(name: "Krungthep", size: 104, skew: 0.12, drop: -10)
        static let current = futuraCondensed
    }

    let progress: Double
    var style: Style = .current
    @Environment(\.colorScheme) private var scheme

    private func font(_ size: CGFloat) -> Font {
        if let name = style.name { return .custom(name, fixedSize: size).monospacedDigit() }
        return .system(size: size, weight: .black).width(.expanded).monospacedDigit()
    }

    private var value: Int { Int((min(max(progress, 0), 1) * 100).rounded(.down)) }

    var body: some View {
        let gradient = LinearGradient(colors: scheme == .dark
                                          ? [Color(red: 0.49, green: 0.36, blue: 1), Color(red: 0.86, green: 0.8, blue: 1)]
                                          : [Color(red: 0.42, green: 0.3, blue: 0.96), Color(red: 0.65, green: 0.45, blue: 1)],
                                      startPoint: .bottomLeading, endPoint: .topTrailing)
        // One gradient across the whole number (applied per digit it would restart on each one).
        glyphs.hidden()
            .overlay { gradient.mask(glyphs) }
            .opacity(scheme == .dark ? 0.2 : 0.16)
            .fixedSize()
            .offset(y: style.drop)
            .animation(.snappy(duration: 0.3), value: value)
            .accessibilityHidden(true)
    }

    private var glyphs: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            // Each digit rolls up on its own (new from below, old out the top), like `.numericText`
            // but without its blur, which got clipped to a hard-edged box around the big glyphs.
            let digits = Array(String(value))
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach((0..<digits.count).reversed(), id: \.self) { place in
                    let d = String(digits[digits.count - 1 - place])
                    ZStack {
                        Text(d)
                            .font(font(style.size))
                            .id("\(place)-\(d)")
                            .transition(.asymmetric(
                                insertion: .offset(y: style.size * 0.35).combined(with: .opacity),
                                removal: .offset(y: -style.size * 0.35).combined(with: .opacity)))
                    }
                }
            }
            Text("%")
                .font(font(style.size * 0.4))
        }
        .kerning(style.name == nil ? -2 : 0)
        // Racing slant for upright faces.
        .transformEffect(CGAffineTransform(a: 1, b: 0, c: -style.skew, d: 1, tx: style.skew * 72, ty: 0))
    }
}
