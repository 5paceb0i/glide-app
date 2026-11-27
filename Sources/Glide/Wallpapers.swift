import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// macOS wallpapers already on this Mac. Glide doesn't ship any Apple artwork: it only lists the
/// full-resolution pictures macOS installed (or the user downloaded) and uses them in place.
enum Wallpapers {
    struct Item: Identifiable, Hashable {
        let name: String
        let path: String
        var id: String { path }
    }

    private static let roots = [
        "/System/Library/Desktop Pictures",
        "/Library/Desktop Pictures",
        "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture",
    ]
    private static let exts: Set<String> = ["heic", "jpg", "jpeg", "png"]

    /// Full-size pictures (≥ 1 MB, which skips thumbnails and tiny solid swatches), by name.
    static func scan() -> [Item] {
        var byName: [String: Item] = [:]
        let fm = FileManager.default
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.fileSizeKey],
                                        options: []) else { continue }
            for case let url as URL in e {
                let name = url.lastPathComponent
                if name == ".thumbnails" || name == "Solid Colors" { e.skipDescendants(); continue }
                guard exts.contains(url.pathExtension.lowercased()),
                      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 1_000_000 else { continue }
                let title = url.deletingPathExtension().lastPathComponent
                if byName[title] == nil { byName[title] = Item(name: title, path: url.path) }
            }
        }
        return byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static let shared: [Item] = scan()

    // MARK: Thumbnails

    private static let cache = NSCache<NSString, CGImage>()

    static func thumbnail(_ path: String) async -> CGImage? {
        if let c = cache.object(forKey: path as NSString) { return c }
        let img = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 260,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }.value
        if let img { cache.setObject(img, forKey: path as NSString) }
        return img
    }

    @MainActor static func chooseImage() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.prompt = "Use as Background"
        panel.message = "Choose an image for the background"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// Wallpapers on this Mac, any custom image in use, and a tile to choose an image.
struct WallpaperGrid: View {
    @EnvironmentObject var model: AppModel
    private let items = Wallpapers.shared

    private var selectedPath: String? {
        model.settings.background == "image" ? model.settings.backgroundImagePath : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Eager rows, not a LazyVGrid: the lazy grid's squares inside the settings scroll view
            // could drive AppKit into an endless layout loop (a crash on opening this subtab).
            let rows = tileRows
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r]) { tile in cell(tile) }
                        // Pad a short last row so its tiles keep the same width as the others.
                        ForEach(0..<(Self.columns - rows[r].count), id: \.self) { _ in Color.clear.gridCellUnsizedAxes(.vertical) }
                    }
                }
            }
            Hint(items.isEmpty
                 ? "No macOS wallpapers found on this Mac. Choose any image instead."
                 : "Wallpapers installed on this Mac. Download more in System Settings › Wallpaper.")
        }
    }

    private static let columns = 4

    private enum Tile: Identifiable {
        case choose
        case image(name: String, path: String)
        var id: String {
            switch self {
            case .choose: return "+choose"
            case .image(_, let path): return path
            }
        }
    }

    private var tileRows: [[Tile]] {
        var tiles: [Tile] = [.choose]
        if let custom = model.settings.backgroundImagePath, !items.contains(where: { $0.path == custom }) {
            tiles.append(.image(name: (custom as NSString).lastPathComponent, path: custom))
        }
        tiles += items.map { .image(name: $0.name, path: $0.path) }
        return stride(from: 0, to: tiles.count, by: Self.columns).map { Array(tiles[$0..<min($0 + Self.columns, tiles.count)]) }
    }

    @ViewBuilder private func cell(_ tile: Tile) -> some View {
        switch tile {
        case .choose:
            ChooseImageTile { if let p = Wallpapers.chooseImage() { select(p) } }
        case .image(let name, let path):
            WallpaperTile(name: name, path: path, selected: selectedPath == path) { select(path) }
        }
    }

    private func select(_ path: String) {
        withAnimation(Theme.hoverAnimation) {
            model.settings.backgroundImagePath = path
            model.settings.background = "image"
        }
    }
}

private struct WallpaperTile: View {
    let name: String
    let path: String
    let selected: Bool
    let action: () -> Void
    @State private var image: CGImage?
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // A square cell sized by the grid column; the picture fills it and is cropped to it.
            Theme.canvas
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .transition(.opacity)
                    }
                }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            // Hover brightens the border; nothing grows or moves.
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(hovering && !selected ? Color.primary.opacity(0.35) : Theme.border))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 2).padding(-2.5).opacity(selected ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help(name)
        .task(id: path) {
            // Set without an animation: animated inserts across a dozen tiles kept the settings
            // scroll view re-laying out while it rendered.
            image = await Wallpapers.thumbnail(path)
        }
    }
}

private struct ChooseImageTile: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    VStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 14))
                        Text("Image").font(.system(size: 10))
                    }
                }
            .foregroundStyle(hovering ? Color.primary : Theme.textMuted)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : Theme.canvas.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help("Choose an image…")
    }
}

/// Wallpaper / Mesh / Gradient pills. One highlight capsule slides to the selected pill (rather
/// than a matchedGeometryEffect between per-pill capsules: interrupting that animation by clicking
/// again mid-slide left two capsules claiming the same geometry and crashed the app in a layout loop).
struct SubtabPills<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T

    private static var spacing: CGFloat { 2 }

    var body: some View {
        let index = CGFloat(items.firstIndex { $0.0 == selection } ?? 0)
        HStack(spacing: Self.spacing) {
            ForEach(items, id: \.0) { item in
                Pill(title: item.1, selected: selection == item.0) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = item.0 }
                }
            }
        }
        .background(alignment: .leading) {
            GeometryReader { g in
                let n = CGFloat(max(items.count, 1))
                let w = (g.size.width - Self.spacing * (n - 1)) / n
                Capsule().fill(Theme.accent.opacity(0.3))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.55)))
                    .frame(width: w, height: g.size.height)
                    .offset(x: index * (w + Self.spacing))
            }
            .allowsHitTesting(false)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: index)
        .padding(3)
        .background(Capsule().fill(Theme.canvas.opacity(0.4)))
        .overlay(Capsule().strokeBorder(Theme.border))
    }

    private struct Pill: View {
        let title: String
        let selected: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(selected || hovering ? Color.primary : Theme.textMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .hoverState($hovering)
            .pointerCursor()
        }
    }
}
