import Foundation

/// Every tunable of the planner and renderer. Missing keys in JSON fall back to defaults
/// (use `RenderSettings.decode(from:)`).
public struct RenderSettings: Codable, Equatable {
    // MARK: Output
    public var outputWidth = 1920
    public var outputHeight = 1080
    public var fps = 60.0
    /// "h264" | "hevc"
    public var codec = "h264"
    /// 0 = automatic (~20 Mbps at 1080p60, scaled by pixel rate).
    public var bitrateMbps = 0.0

    // MARK: Cursor
    public var showCursor = true
    public var cursorSmoothing = true
    /// Critically damped spring stiffness for the cursor (rad/s).
    public var cursorOmega = 28.0
    /// Seconds before/after a click during which the cursor blends to the exact click position.
    public var clickSnapWindow = 0.08
    public var cursorScale = 1.5
    /// Sharpening (0…1) applied when the recording is enlarged (zoom, or a low-resolution source
    /// such as a non-Retina display). Scales with the enlargement.
    public var sharpenUpscaled = 0.8
    public var clickRipple = true

    // Keystroke overlay
    public var showKeystrokes = true
    /// Only ⌘ / ⌃ / ⌥ shortcuts; false also shows named keys (↩ ⌫ ⎋ ⇥ arrows).
    public var keystrokeShortcutsOnly = true
    /// "bottom" | "top"
    public var keystrokePosition = "bottom"
    /// Size multiplier of the keystroke pill.
    public var keystrokeSize = 1.0
    /// "dark" | "light"
    public var keystrokeStyle = "light"

    // Captions (shown once a transcript has been generated)
    public var showCaptions = true
    /// "bottom" | "top"
    public var captionPosition = "bottom"
    /// Size multiplier of the caption text.
    public var captionSize = 1.0
    /// "dark" | "light"
    public var captionStyle = "dark"
    /// Colour the word being spoken.
    public var captionHighlight = true
    /// Save a .srt captions file next to exported videos.
    public var captionsFile = true

    // MARK: Auto zoom
    public var autoZoom = true
    /// Zooms magnify the whole canvas (background, frame and recording) instead of the recording
    /// inside a fixed frame: zooming near an edge shrinks the padding there.
    public var zoomCanvas = true
    public var maxZoom = 2.0
    /// A segment may only grow while its padded bounding box still fits at this zoom.
    public var minZoom = 1.4
    /// Activities closer than this (seconds) can merge into one segment.
    public var mergeGap = 1.5
    /// Padding around activity bounding boxes, as a fraction of the screen width (per side).
    public var padding = 0.15
    public var leadIn = 0.35
    public var holdAfter = 1.0
    /// If the next segment starts more than this many seconds after the last activity, zoom out in between.
    public var zoomOutGap = 2.5
    /// Fraction of the viewport the cursor may roam before the camera follows.
    public var safeArea = 0.7
    public var zoomOmega = 12.2
    public var panOmega = 11.9

    // MARK: Look
    /// Padding around the content, as a fraction of the canvas's shorter side.
    public var inset = 0.07
    /// In output pixels at 1080p; scaled with the output size.
    public var cornerRadius = 14.0
    /// Drop shadow look (see `FrameShadow`), by raw value so unknown names fall back to the default.
    public var shadowStyle = FrameShadow.soft.rawValue
    /// Multiplies the style's opacity (0 = no shadow).
    public var shadowIntensity = 1.0
    /// Multiplies the style's blur and offset.
    public var shadowSize = 1.0
    /// Background preset name (see `BackgroundPreset`) or "image".
    public var background = "candy"
    public var backgroundImagePath: String? = nil

    // MARK: Webcam overlay
    public var showWebcam = true
    /// "topLeft" | "topRight" | "bottomLeft" | "bottomRight"
    public var webcamPosition = "bottomRight"
    /// "circle" | "squircle" | "square" (rounded) | "landscape" (16:9, rounded)
    public var webcamShape = "circle"
    /// Bubble height as a fraction of the canvas's shorter side.
    public var webcamSize = 0.24
    /// Gap to the canvas edge, as a fraction of the shorter side.
    public var webcamMargin = 0.035
    public var webcamMirror = true
    /// Shrink the bubble (down to 65 %) while the screen is zoomed in, so it hides less of it.
    public var webcamShrinkOnZoom = true

    // MARK: Motion blur
    public var motionBlur = true
    /// Upper bound; the renderer picks 1…blurSamples per frame so sub-samples are ≤ ~0.75 px apart.
    public var blurSamples = 32
    public var shutterAngle = 180.0

    public init() {}

    /// Decodes settings, filling any missing keys with defaults.
    public static func decode(from data: Data) throws -> RenderSettings {
        let defaultsData = try JSONEncoder().encode(RenderSettings())
        let defaults = (try JSONSerialization.jsonObject(with: defaultsData) as? [String: Any]) ?? [:]
        let user = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let merged = defaults.merging(user) { _, new in new }
        let mergedData = try JSONSerialization.data(withJSONObject: merged)
        return try JSONDecoder().decode(RenderSettings.self, from: mergedData)
    }

    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self)
    }

    /// Output size scale relative to 1080p (by the shorter side).
    public var lookScale: Double { Double(min(outputWidth, outputHeight)) / 1080.0 }

    // MARK: Canvas

    /// A canvas shape (output aspect ratio) offered in the editor.
    public struct CanvasAspect: Equatable {
        public let id: String
        public let title: String
        public let w: Int
        public let h: Int
        public var ratio: Double { Double(w) / Double(h) }
    }

    public static let canvasAspects: [CanvasAspect] = [
        CanvasAspect(id: "16:9", title: "Wide", w: 16, h: 9),
        CanvasAspect(id: "9:16", title: "Vertical", w: 9, h: 16),
        CanvasAspect(id: "1:1", title: "Square", w: 1, h: 1),
        CanvasAspect(id: "4:3", title: "Standard", w: 4, h: 3),
        CanvasAspect(id: "4:5", title: "Portrait", w: 4, h: 5),
    ]

    /// Export resolutions, by the canvas's shorter side (1080p, 1440p, 4K).
    public static let resolutionTiers: [(title: String, shortSide: Int)] = [("1080p", 1080), ("1440p", 1440), ("4K", 2160)]

    /// Output size for a canvas shape at a resolution tier (both sides even, as encoders want).
    public static func outputSize(aspect a: CanvasAspect, shortSide: Int) -> (width: Int, height: Int) {
        func even(_ v: Double) -> Int { max(Int((v / 2).rounded()) * 2, 2) }
        let s = Double(shortSide)
        return a.w >= a.h ? (even(s * a.ratio), even(s)) : (even(s), even(s / a.ratio))
    }

    /// The preset matching the current output size, if any.
    public var canvasAspect: CanvasAspect? {
        Self.canvasAspects.first { outputWidth * $0.h == outputHeight * $0.w }
            ?? Self.canvasAspects.first { abs(Double(outputWidth) / Double(max(outputHeight, 1)) - $0.ratio) < 0.01 }
    }

    /// The current resolution tier (shorter side), snapped to the nearest preset.
    public var resolutionShortSide: Int {
        let s = min(outputWidth, outputHeight)
        return Self.resolutionTiers.min { abs($0.shortSide - s) < abs($1.shortSide - s) }!.shortSide
    }

    /// Changes the canvas shape, keeping the resolution tier.
    public mutating func setCanvas(_ a: CanvasAspect) {
        (outputWidth, outputHeight) = Self.outputSize(aspect: a, shortSide: resolutionShortSide)
    }

    /// Changes the resolution tier, keeping the canvas shape (16:9 if it matches no preset).
    public mutating func setResolution(shortSide: Int) {
        (outputWidth, outputHeight) = Self.outputSize(aspect: canvasAspect ?? Self.canvasAspects[0], shortSide: shortSide)
    }

    public var effectiveBitrate: Double {
        if bitrateMbps > 0 { return bitrateMbps * 1_000_000 }
        let pixelRate = Double(outputWidth * outputHeight) * fps
        let base = 20_000_000.0 * pixelRate / (1920.0 * 1080.0 * 60.0)
        return codec == "hevc" ? base * 0.7 : base
    }
}

/// A grainy mesh-gradient background: soft radial glows of colour over a base, plus film grain.
/// Colours are sRGB; blob positions are fractions of the canvas (x across, y down), radii are
/// fractions of the canvas height.
public struct BackgroundPreset {
    public struct Blob {
        public let color: (Double, Double, Double)
        public let x: Double
        public let y: Double
        public let radius: Double
        public let strength: Double
        public init(_ color: (Double, Double, Double), _ x: Double, _ y: Double, _ radius: Double, _ strength: Double = 1) {
            self.color = color; self.x = x; self.y = y; self.radius = radius; self.strength = strength
        }
    }

    public let name: String
    public let base: (Double, Double, Double)
    public let blobs: [Blob]   // at most 4
    /// Grain amplitude (sRGB units, ±).
    public let grain: Double
    /// Linear gradient colours (2–4, evenly spaced); empty for a mesh gradient.
    public let stops: [(Double, Double, Double)]
    /// Linear gradient direction, CSS-style degrees: 180 = top→bottom, 135 = top-left→bottom-right.
    public let angle: Double

    public var isLinear: Bool { !stops.isEmpty }

    public init(name: String, base: (Double, Double, Double), blobs: [Blob], grain: Double = 0.1) {
        self.name = name; self.base = base; self.blobs = Array(blobs.prefix(4)); self.grain = grain
        self.stops = []; self.angle = 0
    }

    /// A smooth linear gradient through `colors` (hex RGB).
    public init(name: String, angle: Double = 135, _ colors: [UInt32], grain: Double = 0.018) {
        self.name = name; self.blobs = []; self.grain = grain; self.angle = angle
        self.stops = Array(colors.prefix(4)).map(Self.c)
        self.base = self.stops.first ?? (0, 0, 0)
    }

    /// Unit direction of the linear gradient in screen space (y down).
    public var direction: (x: Double, y: Double) {
        let a = angle * .pi / 180
        return (sin(a), -cos(a))
    }

    private static func c(_ hex: UInt32) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    public static let all: [BackgroundPreset] = [
        BackgroundPreset(name: "candy", base: c(0x2A0F3D), blobs: [
            Blob(c(0xFF4F7B), 0.15, 0.2, 0.75), Blob(c(0x6A5BFF), 0.85, 0.75, 0.8), Blob(c(0xFF9A5C), 0.55, 1.05, 0.45, 0.8)]),
        BackgroundPreset(name: "ember", base: c(0x0B0503), blobs: [
            Blob(c(0xE0A04A), 0.12, 0.22, 0.5), Blob(c(0xC2421A), 0.28, 0.75, 0.55), Blob(c(0x5A1206), 0.75, 0.45, 0.7, 0.9)], grain: 0.13),
        BackgroundPreset(name: "spring", base: c(0x8EDDB2), blobs: [
            Blob(c(0xF0451E), 0.22, 0.55, 0.4), Blob(c(0x120807), 0.1, 0.28, 0.32, 0.9), Blob(c(0xF59B3A), 0.38, 0.62, 0.22, 0.8)], grain: 0.12),
        BackgroundPreset(name: "aurora", base: c(0x04060F), blobs: [
            Blob(c(0x16C98C), 0.25, 0.3, 0.6), Blob(c(0x7A35E8), 0.78, 0.6, 0.65), Blob(c(0x1F4FE0), 0.5, 1.0, 0.5, 0.9)]),
        BackgroundPreset(name: "peach", base: c(0xFAD9C1), blobs: [
            Blob(c(0xF7637F), 0.85, 0.15, 0.6), Blob(c(0xFFA14D), 0.15, 0.85, 0.6), Blob(c(0xB9A3FF), 0.6, 0.95, 0.4, 0.7)], grain: 0.08),
        BackgroundPreset(name: "ocean", base: c(0x020C1F), blobs: [
            Blob(c(0x0E9FB3), 0.2, 0.3, 0.6), Blob(c(0x2547E6), 0.82, 0.7, 0.65), Blob(c(0x5EF0E0), 0.35, 0.05, 0.3, 0.6)]),
        BackgroundPreset(name: "violet", base: c(0x140426), blobs: [
            Blob(c(0xD934A8), 0.82, 0.25, 0.6), Blob(c(0x4D33F2), 0.18, 0.72, 0.65), Blob(c(0xFF9A80), 0.55, 1.0, 0.35, 0.7)]),
        BackgroundPreset(name: "sunrise", base: c(0x1D0B33), blobs: [
            Blob(c(0xFF7A33), 0.5, 1.05, 0.7), Blob(c(0xF04C80), 0.15, 0.6, 0.5), Blob(c(0xFFD966), 0.5, 1.1, 0.35, 0.9)]),
        BackgroundPreset(name: "forest", base: c(0x05140E), blobs: [
            Blob(c(0x2E9958), 0.2, 0.35, 0.6), Blob(c(0xA6D94D), 0.8, 0.8, 0.45, 0.8), Blob(c(0x1A7A7A), 0.75, 0.15, 0.5, 0.8)]),
        BackgroundPreset(name: "midnight", base: c(0x030308), blobs: [
            Blob(c(0x3357F2), 0.85, 0.15, 0.6), Blob(c(0x7A2EC2), 0.12, 0.88, 0.6, 0.9)], grain: 0.1),
        BackgroundPreset(name: "rose", base: c(0x24060E), blobs: [
            Blob(c(0xF26680), 0.25, 0.35, 0.6), Blob(c(0xF2B366), 0.8, 0.75, 0.5, 0.9), Blob(c(0x8C1A40), 0.85, 0.1, 0.4, 0.8)]),
        BackgroundPreset(name: "ice", base: c(0xDCEBF7), blobs: [
            Blob(c(0x739EFF), 0.2, 0.25, 0.55), Blob(c(0xC2A6FF), 0.85, 0.7, 0.55), Blob(c(0x8CEBD4), 0.5, 1.0, 0.4, 0.7)], grain: 0.07),
        BackgroundPreset(name: "lava", base: c(0x060000), blobs: [
            Blob(c(0xE6200D), 0.3, 0.7, 0.55), Blob(c(0xFF7A0D), 0.7, 0.3, 0.45), Blob(c(0xFFC233), 0.5, 0.5, 0.2, 0.6)], grain: 0.13),
        BackgroundPreset(name: "lagoon", base: c(0x06222B), blobs: [
            Blob(c(0x2CE0C4), 0.75, 0.3, 0.55), Blob(c(0xF2D16B), 0.2, 0.85, 0.45, 0.8), Blob(c(0x1A6BD9), 0.15, 0.15, 0.45, 0.8)]),
        BackgroundPreset(name: "berry", base: c(0x1A0418), blobs: [
            Blob(c(0xB3267A), 0.3, 0.3, 0.6), Blob(c(0xF2557A), 0.8, 0.8, 0.5), Blob(c(0x5C2ECC), 0.85, 0.15, 0.45, 0.8)]),
        BackgroundPreset(name: "citrus", base: c(0xFFE07A), blobs: [
            Blob(c(0xFF8A1F), 0.2, 0.8, 0.6), Blob(c(0xFFF5C2), 0.8, 0.2, 0.5), Blob(c(0xF2552E), 0.1, 0.95, 0.35, 0.7)], grain: 0.08),
        BackgroundPreset(name: "sand", base: c(0xE8D9C4), blobs: [
            Blob(c(0xC99A6B), 0.2, 0.8, 0.6), Blob(c(0xF5EBDD), 0.75, 0.25, 0.55), Blob(c(0xA86B4D), 0.9, 0.95, 0.35, 0.6)], grain: 0.09),
        BackgroundPreset(name: "graphite", base: c(0x111114), blobs: [
            Blob(c(0x3A3A44), 0.25, 0.2, 0.7), Blob(c(0x23232A), 0.8, 0.85, 0.6)], grain: 0.09),
        BackgroundPreset(name: "paper", base: c(0xEFEBE4), blobs: [
            Blob(c(0xFFFFFF), 0.3, 0.25, 0.7, 0.8), Blob(c(0xD9D2C7), 0.8, 0.85, 0.6, 0.8)], grain: 0.06),
        BackgroundPreset(name: "neon", base: c(0x05010F), blobs: [
            Blob(c(0x00E5FF), 0.15, 0.25, 0.45), Blob(c(0xD900FF), 0.85, 0.75, 0.5), Blob(c(0x3D5AFE), 0.55, 0.5, 0.3, 0.7)]),
    ] + linear

    /// Smooth linear gradients (shown in their own group).
    public static let linear: [BackgroundPreset] = [
        // Neutrals and soft pastels
        BackgroundPreset(name: "charcoal", [0x2E2E30, 0x161617]),
        BackgroundPreset(name: "silver", [0xB4B4B6, 0x7C7C80]),
        BackgroundPreset(name: "snow", [0xFFFFFF, 0xE4E4E7]),
        BackgroundPreset(name: "honey", [0xF8D894, 0xEBB462]),
        BackgroundPreset(name: "indigo", [0x6F64E6, 0x4536C2]),
        BackgroundPreset(name: "cream", [0xFCFCEC, 0xE9ECCD]),
        BackgroundPreset(name: "lilac", [0xF0E8F5, 0xC9B8DE]),
        BackgroundPreset(name: "blush", [0xFDEBF2, 0xF3C4D7]),
        BackgroundPreset(name: "bubblegum", [0xF8CCDA, 0xEBA2BB]),
        BackgroundPreset(name: "mist", [0xEEF5FF, 0xCADFF9]),
        BackgroundPreset(name: "sky", [0xE0EDFF, 0xA9CAF8]),
        BackgroundPreset(name: "slate", [0x52707F, 0x2B414C]),
        BackgroundPreset(name: "jade", [0x76C4AD, 0x3F9580]),
        BackgroundPreset(name: "apricot", [0xF5C694, 0xE0935C]),
        BackgroundPreset(name: "terracotta", [0xE89878, 0xC9684F]),
        BackgroundPreset(name: "cyan", [0x62D3EE, 0x33A9D6]),
        BackgroundPreset(name: "dusk", [0x877DB4, 0x5A508C]),
        BackgroundPreset(name: "clay", [0xC87875, 0xA14B4B]),
        BackgroundPreset(name: "grape", [0x9C38E4, 0x7219C6]),
        BackgroundPreset(name: "raspberry", [0xF24C74, 0xD62A5A]),
        BackgroundPreset(name: "peach-mauve", [0xF7C3A2, 0xB4899A]),
        BackgroundPreset(name: "black", [0x161616, 0x090909]),
        // Vivid and multi-colour
        BackgroundPreset(name: "deep-sea", [0x0D2A68, 0x2F7FD0, 0xA4DEF1]),
        BackgroundPreset(name: "shell", [0xFCF0E8, 0xEFD0C0]),
        BackgroundPreset(name: "holo", [0xFFF4A0, 0xA9F0CB, 0xFFC6E8, 0xC5B6FF]),
        BackgroundPreset(name: "fire", angle: 160, [0x330805, 0xB3200F, 0xF5A623]),
        BackgroundPreset(name: "pearl", [0xF8EADF, 0xD8C1B3, 0xF5EFEA]),
        BackgroundPreset(name: "cotton-candy", [0xF8B4C8, 0xB7D6F6]),
        BackgroundPreset(name: "lemon", [0xFBF9DE, 0xEBEEC4]),
        BackgroundPreset(name: "tide", [0x3B8C87, 0xDDF0EA]),
        BackgroundPreset(name: "electric", [0x6A3ED8, 0x2D8FE0]),
        BackgroundPreset(name: "latte", [0xEBD5BB, 0xA6886C]),
        BackgroundPreset(name: "mint", [0xD2ECD8, 0x5DA878]),
        BackgroundPreset(name: "steel", [0x384263, 0xC9CDD9]),
        BackgroundPreset(name: "salmon", [0xF4A590, 0xDE7C6B]),
        BackgroundPreset(name: "abyss", [0x1E4B50, 0x3A2742]),
        BackgroundPreset(name: "navy", [0x2154A6, 0x0D2250]),
        BackgroundPreset(name: "periwinkle", [0xEBF0FF, 0xC7D2F8]),
        BackgroundPreset(name: "nude", [0xF7EDE3, 0xE1C1AB]),
        BackgroundPreset(name: "sage", [0xCCD9B4, 0x8CA576]),
        BackgroundPreset(name: "marigold", angle: 180, [0xF59830, 0xFDD340]),
        BackgroundPreset(name: "cherry", [0x8C1431, 0xE24A63]),
        BackgroundPreset(name: "orchid", [0xEDD6E0, 0xBA90AA]),
        BackgroundPreset(name: "twilight", [0x1C2946, 0xC6CDDA]),
        BackgroundPreset(name: "magenta-blue", [0xC8366A, 0x3B6BCC]),
        BackgroundPreset(name: "lime", [0x2B6A1B, 0x8FD34A]),
        BackgroundPreset(name: "frost", [0xA6C6B2, 0xF4F9F6]),
        BackgroundPreset(name: "flamingo", [0xEC5880, 0xF8B8C3]),
        BackgroundPreset(name: "brick", [0x961C24, 0xC83E3E]),
        BackgroundPreset(name: "tangerine", [0xF2622A, 0xFAA53B]),
        BackgroundPreset(name: "wisteria", [0x7865B3, 0xCFBEE7]),
        BackgroundPreset(name: "meadow", [0x2CC7C2, 0x8DE08C, 0xF4D45B]),
        BackgroundPreset(name: "lavender", [0xA6B2FF, 0xDAC3FF]),
        BackgroundPreset(name: "wine", [0x5A090E, 0xA01F28]),
        BackgroundPreset(name: "seafoam", [0x5B9C80, 0xABD6C0]),
        BackgroundPreset(name: "amethyst", [0xE9DAF7, 0x9868D3]),
        BackgroundPreset(name: "plum", [0xC43FBA, 0x6629C4]),
        BackgroundPreset(name: "rosebud", [0xFAAAC4, 0xC2486F]),
        BackgroundPreset(name: "gold", [0xF7D45E, 0xC8922B]),
        BackgroundPreset(name: "bronze", [0x8E6233, 0x3B5E5A]),
        BackgroundPreset(name: "azure", [0xE3F0FF, 0x6AAEF0]),
        BackgroundPreset(name: "iris", [0x7384F6, 0xDDE2FF]),
    ]

    public static func named(_ name: String) -> BackgroundPreset {
        all.first { $0.name == name } ?? all[0]
    }
}

/// A drop shadow is two layers: a tight contact shadow that grounds the edge, and a large soft
/// ambient one, offset downwards, that lifts the content off the background.
public enum FrameShadow: String, CaseIterable, Codable {
    case none, subtle, soft, floating, halo, hard

    public struct Layer: Equatable {
        /// Offset and blur (gaussian sigma) in output px at 1080p; opacity 0…1.
        public var dx, dy, blur, opacity: Double
        public static let off = Layer(dx: 0, dy: 0, blur: 1, opacity: 0)
    }

    public init(name: String) { self = FrameShadow(rawValue: name) ?? .soft }

    public var title: String {
        switch self {
        case .none: return "None"
        case .subtle: return "Subtle"
        case .soft: return "Soft"
        case .floating: return "Floating"
        case .halo: return "Halo"
        case .hard: return "Hard"
        }
    }

    /// Contact and ambient layers.
    public var layers: (contact: Layer, ambient: Layer) {
        switch self {
        case .none: return (.off, .off)
        case .subtle: return (Layer(dx: 0, dy: 1, blur: 2, opacity: 0.18), Layer(dx: 0, dy: 6, blur: 14, opacity: 0.22))
        case .soft: return (Layer(dx: 0, dy: 2, blur: 4, opacity: 0.22), Layer(dx: 0, dy: 18, blur: 36, opacity: 0.42))
        case .floating: return (Layer(dx: 0, dy: 4, blur: 8, opacity: 0.16), Layer(dx: 0, dy: 44, blur: 64, opacity: 0.55))
        case .halo: return (Layer(dx: 0, dy: 0, blur: 3, opacity: 0.18), Layer(dx: 0, dy: 0, blur: 48, opacity: 0.5))
        case .hard: return (Layer(dx: 0, dy: 1, blur: 1.5, opacity: 0.2), Layer(dx: 14, dy: 14, blur: 2, opacity: 0.45))
        }
    }
}
