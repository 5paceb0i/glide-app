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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ChooseImageTile { if let p = Wallpapers.chooseImage() { select(p) } }
                if let custom = model.settings.backgroundImagePath, !items.contains(where: { $0.path == custom }) {
                    WallpaperTile(name: (custom as NSString).lastPathComponent, path: custom, selected: selectedPath == custom) {
                        select(custom)
                    }
                }
                ForEach(items) { w in
                    WallpaperTile(name: w.name, path: w.path, selected: selectedPath == w.path) { select(w.path) }
                }
            }
            Hint(items.isEmpty
                 ? "No macOS wallpapers found on this Mac. Choose any image instead."
                 : "Wallpapers installed on this Mac. Download more in System Settings › Wallpaper.")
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
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 2).padding(-2.5).opacity(selected ? 1 : 0))
            .scaleEffect(hovering && !selected ? 1.06 : 1)
            .shadow(color: .black.opacity(hovering ? 0.3 : 0), radius: 4, y: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help(name)
        .task(id: path) {
            let img = await Wallpapers.thumbnail(path)
            withAnimation(.easeOut(duration: 0.2)) { image = img }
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

/// Wallpaper / Mesh / Gradient pills.
struct SubtabPills<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { item in
                Pill(title: item.1, selected: selection == item.0, ns: ns) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = item.0 }
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.canvas.opacity(0.4)))
        .overlay(Capsule().strokeBorder(Theme.border))
    }

    private struct Pill: View {
        let title: String
        let selected: Bool
        let ns: Namespace.ID
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? Color.primary : hovering ? Color.primary : Theme.textMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .background {
                        if selected {
                            Capsule().fill(Theme.accent.opacity(0.3))
                                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.55)))
                                .matchedGeometryEffect(id: "pill", in: ns)
                        }
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .hoverState($hovering)
            .pointerCursor()
        }
    }
}
