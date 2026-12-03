import GlideCore
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case background, cursor, zoom, keys, captions, camera, audio
    var id: String { rawValue }
    /// Whether the tab shows the pinned "Reset …" button (not for per-recording tabs).
    var hasReset: Bool { self != .audio && self != .captions }

    var title: String {
        switch self {
        case .background: return "Background"
        case .cursor: return "Cursor"
        case .zoom: return "Zoom"
        case .keys: return "Keys"
        case .captions: return "Captions"
        case .camera: return "Camera"
        case .audio: return "Audio"
        }
    }

    var icon: String {
        switch self {
        case .background: return "photo.on.rectangle"
        case .cursor: return "cursorarrow"
        case .zoom: return "plus.magnifyingglass"
        case .keys: return "keyboard"
        case .captions: return "captions.bubble"
        case .camera: return "video"
        case .audio: return "speaker.wave.2"
        }
    }
}

/// The right-hand panel: Background / Cursor / Zoom / Camera / Audio tabs. Selecting the clip or a
/// zoom on the timeline slides in that item's settings; the back arrow deselects it and returns to
/// the last tab.
struct SettingsPanel: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("inspectorTab") private var tab: InspectorTab = .background

    private enum Page: Equatable { case tabs, clip, zoom(String) }

    private var page: Page {
        if let seg = model.selectedZoom { return .zoom(seg.id) }
        if model.clipSelected, model.project != nil { return .clip }
        return .tabs
    }

    var body: some View {
        ZStack {
            switch page {
            case .zoom:
                if let seg = model.selectedZoom {
                    detail(title: "Zoom", icon: "plus.magnifyingglass", back: { model.selectedZoomID = nil }) {
                        SelectedZoomInspector(seg: seg)
                    }
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                }
            case .clip:
                detail(title: "Clip", icon: "film", back: { model.clipSelected = false }) {
                    ClipInspector()
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            case .tabs:
                tabs.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: page)
        .background(Theme.surface)
    }

    /// The pinned Reset button, except on per-recording tabs and on a Keys tab with nothing to show.
    private var showsReset: Bool {
        guard tab.hasReset else { return false }
        if tab == .keys, let p = model.project, !p.events.keys.contains(where: { $0.label != nil }) { return false }
        return true
    }

    private var tabs: some View {
        VStack(spacing: 0) {
            TabBar(selection: $tab)
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(spacing: 12) {
                    switch tab {
                    case .background: BackgroundTab()
                    case .cursor: CursorTab()
                    case .zoom: ZoomTab()
                    case .keys: KeysTab()
                    case .captions: CaptionsTab()
                    case .camera: CameraTab()
                    case .audio: AudioTab()
                    }
                }
                .padding(12)
                // Room to scroll the last card clear of the pinned Reset button.
                .padding(.bottom, showsReset ? 52 : 0)
                .id(tab)
                .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.15), value: tab)
            // Pinned to the bottom over the scrolling cards, which fade out beneath it.
            .overlay(alignment: .bottom) {
                if showsReset {
                    Button { reset(tab) } label: { Label("Reset \(tab.title)", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary))
                        .help("Restore the default \(tab.title.lowercased()) settings")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                        .padding(.bottom, 12)
                        .background(
                            LinearGradient(stops: [.init(color: Theme.surface.opacity(0), location: 0),
                                                   .init(color: Theme.surface, location: 0.55)],
                                           startPoint: .top, endPoint: .bottom)
                                .allowsHitTesting(false))
                }
            }
        }
    }

    private func detail<Content: View>(title: String, icon: String, back: @escaping () -> Void,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) { Image(systemName: "chevron.left") }
                    .buttonStyle(IconButtonStyle())
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Back (Esc)")
                Image(systemName: icon).foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(spacing: 12) { content() }
                    .padding(12)
            }
        }
    }

    private func reset(_ tab: InspectorTab) {
        let d = RenderSettings()
        var s = model.settings
        switch tab {
        case .background:
            s.background = d.background; s.backgroundImagePath = d.backgroundImagePath
            s.inset = d.inset; s.cornerRadius = d.cornerRadius
            s.shadowStyle = d.shadowStyle; s.shadowIntensity = d.shadowIntensity; s.shadowSize = d.shadowSize
        case .camera:
            s.showWebcam = d.showWebcam; s.webcamPosition = d.webcamPosition; s.webcamShape = d.webcamShape
            s.webcamSize = d.webcamSize; s.webcamMargin = d.webcamMargin; s.webcamMirror = d.webcamMirror
            s.webcamShrinkOnZoom = d.webcamShrinkOnZoom
        case .cursor:
            s.showCursor = d.showCursor; s.cursorSmoothing = d.cursorSmoothing; s.cursorOmega = d.cursorOmega
            s.cursorScale = d.cursorScale; s.clickRipple = d.clickRipple
        case .zoom:
            s.autoZoom = d.autoZoom; s.zoomCanvas = d.zoomCanvas; s.maxZoom = d.maxZoom; s.zoomOmega = d.zoomOmega; s.panOmega = d.panOmega
            s.motionBlur = d.motionBlur; s.blurSamples = d.blurSamples; s.shutterAngle = d.shutterAngle
        case .keys:
            s.showKeystrokes = d.showKeystrokes; s.keystrokeShortcutsOnly = d.keystrokeShortcutsOnly
            s.keystrokePosition = d.keystrokePosition; s.keystrokeSize = d.keystrokeSize; s.keystrokeStyle = d.keystrokeStyle
        case .captions:
            s.showCaptions = d.showCaptions; s.captionPosition = d.captionPosition; s.captionStyle = d.captionStyle
            s.captionHighlight = d.captionHighlight; s.captionSize = d.captionSize; s.captionsFile = d.captionsFile
        case .audio:
            break
        }
        withAnimation(.easeOut(duration: 0.2)) { model.settings = s }
    }
}

/// Icon tabs with a sliding highlight.
private struct TabBar: View {
    @Binding var selection: InspectorTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { t in
                TabButton(tab: t, selected: selection == t) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { selection = t }
                }
            }
        }
        .padding(.horizontal, 8)
        // No bottom padding: tabs reach the divider so the marker's line can sit on it.
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        // One marker for the whole strip, placed over the selected tab's content, so a change of tab
        // slides it (and resizes it to the new label) rather than fading one out and another in.
        .backgroundPreferenceValue(SelectedTabBounds.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let r = proxy[anchor]
                    TabMarker()
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        // Animate on the marker's own position: the selection is @AppStorage, and its
                        // writes don't carry the tap's withAnimation transaction.
                        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: r)
                }
            }
        }
        // The strip itself is the container: tabs sit directly on its colour.
        .background(Theme.canvas.opacity(0.6))
    }
}

/// Bounds of the selected tab's content (icon + label, down to the divider).
private struct SelectedTabBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct TabButton: View {
    let tab: InspectorTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.icon).font(.system(size: 14, weight: .regular))
                Text(tab.title).font(.system(size: 9.5, weight: .regular)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(selected ? Color.primary : hovering ? Color.primary.opacity(0.85) : Theme.textMuted)
            .padding(.top, 7)
            .padding(.bottom, 7 + 8)
            .padding(.horizontal, 2)
            .anchorPreference(key: SelectedTabBounds.self, value: .bounds) { selected ? $0 : nil }
            .frame(maxWidth: .infinity)
            .background(alignment: .top) {
                if hovering && !selected {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.hover).padding(.bottom, 8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help(tab.title)
    }
}

/// The selected tab's marker, in the style of the export progress bar's leading edge: a bright violet
/// line on the divider, as wide as the tab's content, with a glow and a faint wash rising from it.
/// Clipped at the line, so nothing spills below it.
private struct TabMarker: View {
    @Environment(\.colorScheme) private var scheme
    private static let violet = Color(red: 0xA7 / 255.0, green: 0x72 / 255.0, blue: 1)
    private static let lavender = Color(red: 0xD4 / 255.0, green: 0xC6 / 255.0, blue: 1)

    var body: some View {
        let dark = scheme == .dark
        ZStack(alignment: .bottom) {
            // Wash: a tint fading up from the line and out at the sides.
            LinearGradient(colors: [Self.violet.opacity(dark ? 0.16 : 0.12), Self.violet.opacity(0)],
                           startPoint: .bottom, endPoint: .top)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25),
                                             .init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            // Glow: an ellipse centred on the line; the clip keeps only its upper half.
            Ellipse()
                .fill(Self.violet.opacity(dark ? 0.6 : 0.45))
                .frame(height: 16)
                .blur(radius: 7)
                .offset(y: 8)
            // The line: full strength across the content, tapering only at the very ends.
            let core = dark ? Self.lavender : Self.violet
            Capsule()
                .fill(LinearGradient(stops: [.init(color: Self.violet.opacity(0.3), location: 0),
                                             .init(color: core, location: 0.15),
                                             .init(color: core, location: 0.85),
                                             .init(color: Self.violet.opacity(0.3), location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 2)
                .shadow(color: Self.violet.opacity(0.8), radius: 3)
        }
        .clipShape(Rectangle().inset(by: -12).offset(y: -12))
        .allowsHitTesting(false)
    }
}

// MARK: - Tabs

private struct BackgroundTab: View {
    @EnvironmentObject var model: AppModel
    @State private var group: BackgroundGroup = .mesh

    enum BackgroundGroup: Hashable { case wallpaper, mesh, gradient }

    /// The group holding the current background.
    private var currentGroup: BackgroundGroup {
        if model.settings.background == "image" { return .wallpaper }
        return BackgroundPreset.named(model.settings.background).isLinear ? .gradient : .mesh
    }

    var body: some View {
        Card("Background") {
            SubtabPills(items: [(BackgroundGroup.wallpaper, "Wallpaper"), (.mesh, "Mesh"), (.gradient, "Gradient")],
                        selection: $group)
            Group {
                switch group {
                case .wallpaper: WallpaperGrid()
                case .mesh: BackgroundSwatches(presets: BackgroundPreset.all.filter { !$0.isLinear }, selection: $model.settings.background)
                case .gradient:
                    // Many presets: show ~5½ rows (the half row hints at more) and scroll the rest.
                    // The padding keeps the selection ring (drawn 2.5 pt outside) from being clipped.
                    ScrollView {
                        BackgroundSwatches(presets: BackgroundPreset.linear, selection: $model.settings.background)
                            .padding(4)
                    }
                    .padding(-4)
                    .frame(maxHeight: 280)
                }
            }
            .transition(.opacity)
            .id(group)
        }
        .onAppear { group = currentGroup }
        Card("Frame") {
            SettingSlider(title: "Padding", value: $model.settings.inset, range: 0...0.2, format: "%.0f%%", scale: 100)
            SettingSlider(title: "Corner radius", value: $model.settings.cornerRadius, range: 0...40, format: "%.0f px")
        }
        Card("Shadow") {
            ShadowStylePicker(selection: $model.settings.shadowStyle)
            let none = FrameShadow(name: model.settings.shadowStyle) == .none
            SettingSlider(title: "Intensity", value: $model.settings.shadowIntensity, range: 0...1.5, format: "%.0f%%", scale: 100)
                .disabled(none)
            SettingSlider(title: "Size", value: $model.settings.shadowSize, range: 0.25...2, format: "%.0f%%", scale: 100)
                .disabled(none)
        }
    }
}

/// Shadow styles as small previews: a card on a light ground with the style's two layers.
private struct ShadowStylePicker: View {
    @Binding var selection: String

    var body: some View {
        let current = FrameShadow(name: selection)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(FrameShadow.allCases, id: \.self) { style in
                ShadowTile(style: style, selected: style == current) {
                    withAnimation(Theme.hoverAnimation) { selection = style.rawValue }
                }
            }
        }
    }
}

private struct ShadowTile: View {
    let style: FrameShadow
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        // The preview card is ~1/4 of a 1080p frame's content, so shadows are drawn at 1/4 size
        // (SwiftUI's radius is roughly 2 sigma).
        let k = 0.25
        let l = style.layers
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Color(white: 0.86)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(l.contact.opacity), radius: l.contact.blur * k * 2,
                                x: l.contact.dx * k, y: l.contact.dy * k)
                        .shadow(color: .black.opacity(l.ambient.opacity), radius: l.ambient.blur * k * 2,
                                x: l.ambient.dx * k, y: l.ambient.dy * k)
                        .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 13)
                }
                .aspectRatio(1.5, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(hovering && !selected ? Color.primary.opacity(0.35) : Theme.border))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 2).padding(-2.5).opacity(selected ? 1 : 0))
                Text(style.title)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
    }
}

/// Grid of background presets as swatches.
private struct BackgroundSwatches: View {
    let presets: [BackgroundPreset]
    @Binding var selection: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            ForEach(presets, id: \.name) { p in
                Swatch(preset: p, selected: selection == p.name) {
                    withAnimation(Theme.hoverAnimation) { selection = p.name }
                }
            }
        }
    }
}

private struct Swatch: View {
    let preset: BackgroundPreset
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            MeshSwatch(preset: preset)
                .aspectRatio(1.3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                // Hover brightens the border; nothing grows or moves.
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(hovering && !selected ? Color.primary.opacity(0.35) : Theme.border))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 2).padding(-2.5).opacity(selected ? 1 : 0))
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help(preset.name.replacingOccurrences(of: "-", with: " ").capitalized)
    }
}

/// The preset drawn like the renderer does: base fill plus gaussian-like radial glows (no grain).
private struct MeshSwatch: View {
    let preset: BackgroundPreset

    var body: some View {
        if preset.isLinear {
            // Same geometry as the shader: the gradient line spans corner to corner.
            let d = preset.direction, k = (abs(d.x) + abs(d.y)) / 2
            LinearGradient(colors: preset.stops.map { Color(red: $0.0, green: $0.1, blue: $0.2) },
                           startPoint: UnitPoint(x: 0.5 - d.x * k, y: 0.5 - d.y * k),
                           endPoint: UnitPoint(x: 0.5 + d.x * k, y: 0.5 + d.y * k))
        } else {
            mesh
        }
    }

    private var mesh: some View {
        Canvas { ctx, size in
            func color(_ c: (Double, Double, Double), _ a: Double) -> Color { Color(red: c.0, green: c.1, blue: c.2).opacity(a) }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color(preset.base, 1)))
            for b in preset.blobs {
                // exp(-2.2 d²/r²) sampled at 0, .25, .5, .75, 1, 1.4 × r.
                let s = b.strength, r = b.radius * size.height * 1.4
                let stops: [Gradient.Stop] = [
                    .init(color: color(b.color, s), location: 0),
                    .init(color: color(b.color, s * 0.87), location: 0.18),
                    .init(color: color(b.color, s * 0.58), location: 0.36),
                    .init(color: color(b.color, s * 0.29), location: 0.54),
                    .init(color: color(b.color, s * 0.11), location: 0.71),
                    .init(color: color(b.color, 0), location: 1),
                ]
                let center = CGPoint(x: b.x * size.width, y: b.y * size.height)
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(stops: stops), center: center, startRadius: 0, endRadius: r))
            }
        }
    }
}

private struct CursorTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Cursor") {
            Toggle("Show cursor", isOn: $model.settings.showCursor)
            SettingSlider(title: "Size", value: $model.settings.cursorScale, range: 0.5...3.0, format: "%.2f×")
                .disabled(!model.settings.showCursor)
        }
        Card("Movement") {
            Toggle("Smooth movement", isOn: $model.settings.cursorSmoothing)
            SettingSlider(title: "Smoothing ω", value: $model.settings.cursorOmega, range: 5...60, format: "%.0f")
                .disabled(!model.settings.cursorSmoothing)
        }
        Card("Clicks") {
            Toggle("Click ripple", isOn: $model.settings.clickRipple)
        }
    }
}

private struct ZoomTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZoomListSection()
        Card("Auto zoom") {
            Toggle("Auto zoom", isOn: $model.settings.autoZoom)
                .help("Zoom in automatically on clicks and typing, for every recording")
            Toggle("Zoom whole canvas", isOn: $model.settings.zoomCanvas)
                .help("Zooms magnify the background and frame too, so zooming near an edge shrinks the padding there")
            SettingSlider(title: "Max zoom", value: $model.settings.maxZoom, range: 1.0...3.5, format: "%.2f×")
            SettingSlider(title: "Zoom animation speed", value: $model.settings.zoomOmega, range: 2...20, format: "%.1f")
            SettingSlider(title: "Pan animation speed", value: $model.settings.panOmega, range: 2...20, format: "%.1f")
        }
        Card("Motion blur") {
            Toggle("Motion blur", isOn: $model.settings.motionBlur)
            SettingSlider(title: "Max samples", value: Binding(get: { Double(model.settings.blurSamples) },
                                                               set: { model.settings.blurSamples = Int($0.rounded()) }),
                          range: 2...64, format: "%.0f")
                .disabled(!model.settings.motionBlur)
            SettingSlider(title: "Shutter angle", value: $model.settings.shutterAngle, range: 30...360, format: "%.0f°")
                .disabled(!model.settings.motionBlur)
        }
    }
}

private struct KeysTab: View {
    @EnvironmentObject var model: AppModel

    private var recordedShortcuts: Int {
        model.project?.events.keys.filter { $0.label != nil }.count ?? 0
    }

    var body: some View {
        if model.project != nil && recordedShortcuts == 0 {
            EmptyTabNote(icon: "keyboard", text: "No shortcuts in this recording.")
        } else {
            settings
        }
    }

    @ViewBuilder private var settings: some View {
        Card("Keystrokes") {
            Toggle("Show key presses", isOn: $model.settings.showKeystrokes)
            Group {
                SettingRow("Show") {
                    HStack(spacing: 6) {
                        Chip(title: "Shortcuts", selected: model.settings.keystrokeShortcutsOnly) {
                            model.settings.keystrokeShortcutsOnly = true
                        }
                        Chip(title: "+ ↩ ⌫ ⎋", selected: !model.settings.keystrokeShortcutsOnly) {
                            model.settings.keystrokeShortcutsOnly = false
                        }
                    }
                    .frame(width: 170)
                }
                SettingRow("Position") {
                    HStack(spacing: 6) {
                        Chip(title: "Bottom", selected: model.settings.keystrokePosition == "bottom") {
                            model.settings.keystrokePosition = "bottom"
                        }
                        Chip(title: "Top", selected: model.settings.keystrokePosition == "top") {
                            model.settings.keystrokePosition = "top"
                        }
                    }
                    .frame(width: 170)
                }
                SettingRow("Style") {
                    HStack(spacing: 6) {
                        Chip(title: "Dark", selected: model.settings.keystrokeStyle == "dark") { model.settings.keystrokeStyle = "dark" }
                        Chip(title: "Light", selected: model.settings.keystrokeStyle == "light") { model.settings.keystrokeStyle = "light" }
                    }
                    .frame(width: 170)
                }
                SettingSlider(title: "Size", value: $model.settings.keystrokeSize, range: 0.6...1.8, format: "%.0f%%", scale: 100)
            }
            .disabled(!model.settings.showKeystrokes)
        }
        Hint("Only shortcuts (⌘ ⌃ ⌥ combinations) and keys like ↩ ⌫ ⎋ are recorded. Typed text is never stored.")
    }
}

private struct CameraTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.project?.manifest.webcam == nil {
            EmptyTabNote(icon: "video.slash", text: "This recording has no camera. Turn on the camera in the recording bar before recording.")
        } else {
            Card("Webcam") {
                Toggle("Show webcam", isOn: $model.settings.showWebcam)
                Group {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Shape").font(.system(size: 12.5))
                        WebcamShapePicker(selection: $model.settings.webcamShape)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Position").font(.system(size: 12.5))
                        WebcamPositionPicker(selection: $model.settings.webcamPosition, shape: model.settings.webcamShape)
                    }
                    SettingSlider(title: "Size", value: $model.settings.webcamSize, range: 0.1...0.45, format: "%.0f%%", scale: 100)
                    Toggle("Shrink while zoomed in", isOn: $model.settings.webcamShrinkOnZoom)
                    Toggle("Mirror", isOn: $model.settings.webcamMirror)
                }
                .disabled(!model.settings.showWebcam)
            }
        }
    }
}

/// Tiles drawing the bubble shapes.
private struct WebcamShapePicker: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 8) {
            tile("circle", "Circle")
            tile("squircle", "Squircle")
            tile("square", "Rounded")
            tile("landscape", "Landscape")
        }
    }

    private func tile(_ value: String, _ title: String) -> some View {
        ShapeTile(shape: value, title: title, selected: selection == value) {
            withAnimation(Theme.hoverAnimation) { selection = value }
        }
    }
}

private struct ShapeTile: View {
    let shape: String
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Group {
                    switch shape {
                    case "circle": Circle().frame(width: 22, height: 22)
                    case "squircle": Squircle().frame(width: 22, height: 22)
                    case "landscape": RoundedRectangle(cornerRadius: 4).frame(width: 34, height: 20)
                    default: RoundedRectangle(cornerRadius: 5).frame(width: 22, height: 22)
                    }
                }
                .foregroundStyle(selected ? Theme.accent : Theme.textMuted.opacity(0.8))
                .frame(height: 24)
                Text(title).font(.system(size: 11)).foregroundStyle(selected ? Color.primary : Theme.textMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.accentSoft : hovering ? Theme.hover : Theme.canvas.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .hoverState($hovering)
        .pointerCursor()
    }
}

/// A miniature canvas with a target in each corner; the chosen corner shows the bubble.
private struct WebcamPositionPicker: View {
    @Binding var selection: String
    let shape: String

    private let corners = ["topLeft", "topRight", "bottomLeft", "bottomRight"]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9)
                .fill(Theme.canvas.opacity(0.6))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
            // The recording, inset like on the canvas.
            RoundedRectangle(cornerRadius: 4)
                .fill(Theme.hover)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.border))
                .padding(.horizontal, 26).padding(.vertical, 14)
            VStack {
                HStack { corner("topLeft"); Spacer(); corner("topRight") }
                Spacer()
                HStack { corner("bottomLeft"); Spacer(); corner("bottomRight") }
            }
            .padding(6)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    private func corner(_ value: String) -> some View {
        CornerTarget(selected: selection == value, shape: shape) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selection = value }
        }
        .help(value.replacingOccurrences(of: "L", with: " l").replacingOccurrences(of: "R", with: " r").capitalized)
    }
}

private struct CornerTarget: View {
    let selected: Bool
    let shape: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if selected {
                    bubble.fill(Theme.accent)
                        .shadow(color: Theme.accent.opacity(0.5), radius: 4)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    bubble.stroke(hovering ? Theme.accent : Theme.textMuted.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 1.5, dash: hovering ? [] : [3, 2]))
                        .background(bubble.fill(hovering ? Theme.accentSoft : .clear))
                }
            }
            .frame(width: shape == "landscape" ? 44 : 28, height: shape == "landscape" ? 26 : 28)
            .frame(width: 46, height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .hoverState($hovering)
        .pointerCursor()
    }

    private var bubble: AnyShape {
        switch shape {
        case "circle": return AnyShape(Circle())
        case "squircle": return AnyShape(Squircle())
        case "landscape": return AnyShape(RoundedRectangle(cornerRadius: 5))
        default: return AnyShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Superellipse |x|^5 + |y|^5 = 1, matching the rendered squircle bubble.
struct Squircle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let n = 5.0, steps = 96
        for i in 0...steps {
            let t = Double(i) / Double(steps) * 2 * .pi
            let c = cos(t), s = sin(t)
            let x = copysign(pow(abs(c), 2 / n), c), y = copysign(pow(abs(s), 2 / n), s)
            let pt = CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

private struct AudioTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.audioTracks.isEmpty {
            EmptyTabNote(icon: "speaker.slash",
                         text: "This recording has no audio. Turn on system audio or the microphone in the recording bar before recording.")
        } else {
            AudioInspector()
        }
    }
}

struct EmptyTabNote: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Theme.textMuted)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Theme.hover))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28).padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
    }
}
