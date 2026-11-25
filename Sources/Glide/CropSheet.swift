import AVFoundation
import GlideCore
import SwiftUI

/// Modal for cropping the recording: a frame of the raw recording with a draggable crop box.
/// The crop is stored in the project's edits (video pixels), so it's undoable and resettable.
struct CropSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rect = CGRect.zero
    @State private var aspect: Double? = nil
    @State private var frame: CGImage?

    private var videoSize: CGSize {
        guard let m = model.project?.manifest else { return CGSize(width: 16, height: 9) }
        return CGSize(width: m.videoWidth, height: m.videoHeight)
    }
    private var fullRect: CGRect { CGRect(origin: .zero, size: videoSize) }
    private var isFull: Bool { rect.integral == fullRect }

    private static let aspects: [(title: String, value: Double?)] = [
        ("Free", nil), ("16:9", 16.0 / 9.0), ("4:3", 4.0 / 3.0), ("1:1", 1), ("9:16", 9.0 / 16.0),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "crop")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.accentSoft))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Crop video").font(.system(size: 15, weight: .medium))
                    Text("\(Int(rect.width.rounded())) × \(Int(rect.height.rounded())) px")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                        .contentTransition(.numericText())
                }
            }

            CropEditor(rect: $rect, aspect: aspect, videoSize: videoSize, image: frame)
                .frame(maxWidth: .infinity)
                .frame(height: 400)

            VStack(alignment: .leading, spacing: 8) {
                SheetLabel("Aspect ratio")
                HStack(spacing: 6) {
                    ForEach(Self.aspects, id: \.title) { a in
                        Chip(title: a.title, selected: aspect == a.value) {
                            aspect = a.value
                            if let v = a.value { withAnimation(.easeOut(duration: 0.2)) { rect = fitted(aspect: v) } }
                        }
                        .frame(width: 64)
                    }
                }
            }
            .padding(.bottom, 8)

            VStack(spacing: 12) {
                Rectangle().fill(Theme.border).frame(height: 1)
                    .padding(.horizontal, -22)
                HStack(spacing: 8) {
                    Button {
                        aspect = nil
                        withAnimation(.easeOut(duration: 0.2)) { rect = fullRect }
                    } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .disabled(isFull)
                        .help("Back to the full recording")
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .buttonStyle(GlideButtonStyle(kind: .secondary, size: .large))
                        .keyboardShortcut(.cancelAction)
                    Button {
                        model.setCrop(isFull ? nil : PixelRect(minX: rect.minX, minY: rect.minY, maxX: rect.maxX, maxY: rect.maxY))
                        dismiss()
                    } label: { Label("Apply", systemImage: "checkmark") }
                        .buttonStyle(GlideButtonStyle(kind: .primary, size: .large))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding([.horizontal, .top], 22)
        .padding(.bottom, 12)
        .frame(width: 760)
        .background(Theme.surface)
        .focusEffectDisabled()
        .onAppear {
            if let c = model.edits.crop {
                rect = CGRect(x: c.minX, y: c.minY, width: c.width, height: c.height).intersection(fullRect)
            } else {
                rect = fullRect
            }
            if rect.isEmpty { rect = fullRect }
        }
        .task { await loadFrame() }
    }

    /// The largest rect of `aspect` inside the video, centred on the current crop where possible.
    private func fitted(aspect a: Double) -> CGRect {
        let W = videoSize.width, H = videoSize.height
        var w = W, h = W / a
        if h > H { h = H; w = H * a }
        let x = min(max(rect.midX - w / 2, 0), W - w), y = min(max(rect.midY - h / 2, 0), H - h)
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    /// A frame of the raw recording at the playhead.
    private func loadFrame() async {
        guard let project = model.project else { return }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: project.screenURL))
        gen.maximumSize = CGSize(width: 1600, height: 1600)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let t = CMTime(seconds: model.preview.currentTime, preferredTimescale: 600)
        if let img = try? await gen.image(at: t).image {
            withAnimation(.easeOut(duration: 0.2)) { frame = img }
        }
    }
}

/// The frame with a crop box: dimmed outside, rule-of-thirds inside, handles on corners and edges,
/// drag inside to move. `rect` is in video pixels.
private struct CropEditor: View {
    @Binding var rect: CGRect
    let aspect: Double?
    let videoSize: CGSize
    let image: CGImage?
    @State private var dragStart: CGRect?

    private let minSize: CGFloat = 32

    var body: some View {
        GeometryReader { geo in
            let k = min(geo.size.width / videoSize.width, geo.size.height / videoSize.height)
            let shown = CGSize(width: videoSize.width * k, height: videoSize.height * k)
            let r = CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
            ZStack(alignment: .topLeading) {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    } else {
                        Theme.canvas.overlay(ProgressView().controlSize(.small))
                    }
                }
                .frame(width: shown.width, height: shown.height)

                // Dim outside the crop.
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: shown))
                    p.addRect(r)
                }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                // Box, thirds, and the move area.
                ZStack {
                    Rectangle().fill(Color.white.opacity(0.001))
                    Path { p in
                        for i in 1...2 {
                            let x = r.width * CGFloat(i) / 3, y = r.height * CGFloat(i) / 3
                            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: r.height))
                            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.3), lineWidth: 0.5)
                    Rectangle().strokeBorder(Color.white, lineWidth: 1.5)
                }
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .gesture(drag(k) { s, dx, dy in moved(s, dx, dy) })
                .onHover { inside in if inside { NSCursor.openHand.push() } else { NSCursor.pop() } }

                ForEach(Self.handles, id: \.self) { h in
                    handle(h)
                        .position(x: r.minX + r.width * CGFloat(h.x + 1) / 2, y: r.minY + r.height * CGFloat(h.y + 1) / 2)
                        .gesture(drag(k) { s, dx, dy in resized(s, h, dx, dy) })
                        .resizeCursor()
                }
            }
            .frame(width: shown.width, height: shown.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: Handles

    struct Handle: Hashable { let x: Int, y: Int } // -1 = min edge, 1 = max edge, 0 = middle
    static let handles: [Handle] = [
        Handle(x: -1, y: -1), Handle(x: 0, y: -1), Handle(x: 1, y: -1), Handle(x: 1, y: 0),
        Handle(x: 1, y: 1), Handle(x: 0, y: 1), Handle(x: -1, y: 1), Handle(x: -1, y: 0),
    ]

    @ViewBuilder private func handle(_ h: Handle) -> some View {
        let corner = h.x != 0 && h.y != 0
        let w: CGFloat = corner ? 12 : (h.x == 0 ? 22 : 6), ht: CGFloat = corner ? 12 : (h.y == 0 ? 22 : 6)
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(width: w, height: ht)
            .frame(width: 28, height: 28) // larger hit area
            .contentShape(Rectangle())
    }

    private func drag(_ k: CGFloat, _ change: @escaping (CGRect, CGFloat, CGFloat) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                let s = dragStart ?? rect
                if dragStart == nil { dragStart = rect }
                rect = change(s, v.translation.width / k, v.translation.height / k).integral
            }
            .onEnded { _ in dragStart = nil }
    }

    // MARK: Geometry (video pixels)

    private func moved(_ s: CGRect, _ dx: CGFloat, _ dy: CGFloat) -> CGRect {
        CGRect(x: min(max(s.minX + dx, 0), videoSize.width - s.width),
               y: min(max(s.minY + dy, 0), videoSize.height - s.height), width: s.width, height: s.height)
    }

    private func resized(_ s: CGRect, _ h: Handle, _ dx: CGFloat, _ dy: CGFloat) -> CGRect {
        let W = videoSize.width, H = videoSize.height
        var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
        if h.x == -1 { minX = min(max(minX + dx, 0), maxX - minSize) }
        if h.x == 1 { maxX = max(min(maxX + dx, W), minX + minSize) }
        if h.y == -1 { minY = min(max(minY + dy, 0), maxY - minSize) }
        if h.y == 1 { maxY = max(min(maxY + dy, H), minY + minSize) }
        guard let a = aspect.map({ CGFloat($0) }) else { return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }

        // Keep the aspect: corners follow the larger change; edges resize the other side around its centre.
        var w = maxX - minX, ht = maxY - minY
        if h.x != 0 && h.y != 0 { if w / a > ht { ht = w / a } else { w = ht * a } }
        else if h.x != 0 { ht = w / a } else { w = ht * a }
        // Room from the fixed side (or around the centre for the middle axis).
        let availW = h.x == -1 ? s.maxX : h.x == 1 ? W - s.minX : 2 * min(s.midX, W - s.midX)
        let availH = h.y == -1 ? s.maxY : h.y == 1 ? H - s.minY : 2 * min(s.midY, H - s.midY)
        if w > availW { w = availW; ht = w / a }
        if ht > availH { ht = availH; w = ht * a }
        let x = h.x == -1 ? s.maxX - w : h.x == 1 ? s.minX : s.midX - w / 2
        let y = h.y == -1 ? s.maxY - ht : h.y == 1 ? s.minY : s.midY - ht / 2
        return CGRect(x: x, y: y, width: w, height: ht)
    }
}
