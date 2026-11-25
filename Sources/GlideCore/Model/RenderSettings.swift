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

    // MARK: Auto zoom
    public var autoZoom = true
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
    public var zoomOmega = 7.0
    public var panOmega = 9.0

    // MARK: Look
    /// Padding around the content, as a fraction of the canvas's shorter side.
    public var inset = 0.07
    /// In output pixels at 1080p; scaled with the output size.
    public var cornerRadius = 14.0
    public var shadowRadius = 36.0
    public var shadowOpacity = 0.5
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

    public init(name: String, base: (Double, Double, Double), blobs: [Blob], grain: Double = 0.1) {
        self.name = name; self.base = base; self.blobs = Array(blobs.prefix(4)); self.grain = grain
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
    ]

    public static func named(_ name: String) -> BackgroundPreset {
        all.first { $0.name == name } ?? all[0]
    }
}
