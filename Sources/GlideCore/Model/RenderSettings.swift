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
    public var keystrokeStyle = "dark"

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
    /// "circle" | "square" (rounded) | "landscape" (16:9, rounded)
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

public struct BackgroundPreset {
    public let name: String
    /// sRGB colors, top-left → bottom-right.
    public let from: (Double, Double, Double)
    public let to: (Double, Double, Double)

    public static let all: [BackgroundPreset] = [
        BackgroundPreset(name: "candy", from: (0.988, 0.361, 0.490), to: (0.416, 0.510, 0.984)),
        BackgroundPreset(name: "ocean", from: (0.180, 0.192, 0.573), to: (0.106, 0.808, 0.890)),
        BackgroundPreset(name: "sunset", from: (1.000, 0.494, 0.373), to: (0.996, 0.706, 0.482)),
        BackgroundPreset(name: "midnight", from: (0.059, 0.125, 0.153), to: (0.173, 0.325, 0.392)),
        BackgroundPreset(name: "forest", from: (0.075, 0.306, 0.369), to: (0.443, 0.698, 0.502)),
        BackgroundPreset(name: "graphite", from: (0.16, 0.16, 0.17), to: (0.10, 0.10, 0.11)),
        BackgroundPreset(name: "paper", from: (0.96, 0.95, 0.93), to: (0.88, 0.87, 0.85)),
        BackgroundPreset(name: "aurora", from: (0.000, 0.812, 0.639), to: (0.212, 0.231, 0.878)),
        BackgroundPreset(name: "peach", from: (1.000, 0.855, 0.725), to: (0.988, 0.459, 0.565)),
        BackgroundPreset(name: "lavender", from: (0.761, 0.690, 0.996), to: (0.443, 0.380, 0.910)),
        BackgroundPreset(name: "mint", from: (0.741, 0.973, 0.835), to: (0.208, 0.725, 0.596)),
        BackgroundPreset(name: "flamingo", from: (0.996, 0.427, 0.596), to: (0.729, 0.235, 0.875)),
        BackgroundPreset(name: "citrus", from: (0.996, 0.886, 0.369), to: (0.988, 0.533, 0.208)),
        BackgroundPreset(name: "sky", from: (0.537, 0.820, 0.996), to: (0.247, 0.420, 0.945)),
        BackgroundPreset(name: "berry", from: (0.471, 0.110, 0.420), to: (0.957, 0.329, 0.471)),
        BackgroundPreset(name: "dusk", from: (0.153, 0.118, 0.345), to: (0.871, 0.388, 0.443)),
        BackgroundPreset(name: "deep sea", from: (0.016, 0.110, 0.231), to: (0.067, 0.427, 0.557)),
        BackgroundPreset(name: "ember", from: (0.149, 0.051, 0.051), to: (0.851, 0.263, 0.149)),
        BackgroundPreset(name: "lime", from: (0.831, 0.988, 0.475), to: (0.227, 0.776, 0.443)),
        BackgroundPreset(name: "steel", from: (0.553, 0.604, 0.678), to: (0.235, 0.267, 0.322)),
        BackgroundPreset(name: "rose gold", from: (0.957, 0.808, 0.773), to: (0.749, 0.506, 0.486)),
        BackgroundPreset(name: "neon", from: (0.000, 0.898, 1.000), to: (0.851, 0.000, 1.000)),
        BackgroundPreset(name: "charcoal", from: (0.231, 0.239, 0.267), to: (0.039, 0.043, 0.051)),
    ]

    public static func named(_ name: String) -> BackgroundPreset {
        all.first { $0.name == name } ?? all[0]
    }
}
