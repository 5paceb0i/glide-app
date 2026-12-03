import AVFoundation
import CoreVideo
import Metal
import simd

/// Where the screen content sits on the output canvas (output pixels, top-left origin).
public struct CanvasLayout: Equatable {
    public var canvasWidth: Double
    public var canvasHeight: Double
    public var contentX: Double
    public var contentY: Double
    public var contentWidth: Double
    public var contentHeight: Double

    public static func compute(canvasWidth W: Double, canvasHeight H: Double, inset: Double,
                               sourceWidth: Double, sourceHeight: Double) -> CanvasLayout {
        let pad = inset * min(W, H)
        let availW = max(W - 2 * pad, 1), availH = max(H - 2 * pad, 1)
        let aspect = sourceWidth / sourceHeight
        var w = availW, h = availW / aspect
        if h > availH { h = availH; w = availH * aspect }
        return CanvasLayout(canvasWidth: W, canvasHeight: H, contentX: (W - w) / 2, contentY: (H - h) / 2,
                            contentWidth: w, contentHeight: h)
    }

    public static func compute(settings s: RenderSettings, sourceWidth: Double, sourceHeight: Double) -> CanvasLayout {
        compute(canvasWidth: Double(s.outputWidth), canvasHeight: Double(s.outputHeight), inset: s.inset,
                sourceWidth: sourceWidth, sourceHeight: sourceHeight)
    }
}

// Mirrors the Metal structs (all float4 → identical layout).
private struct Uniforms {
    var canvas = SIMD4<Float>.zero
    var content = SIMD4<Float>.zero
    var look = SIMD4<Float>.zero
    var bgBase = SIMD4<Float>.zero
    var bgInfo = SIMD4<Float>.zero
    var bgBlob: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var bgBlobColor: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var bgXform = SIMD4<Float>.zero
    var src = SIMD4<Float>.zero
    var zoom = SIMD4<Float>.zero
    var cursorInfo = SIMD4<Float>.zero
    var ripple: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var rippleInfo = SIMD4<Float>.zero
    var camRect = SIMD4<Float>.zero
    var camInfo = SIMD4<Float>.zero
    var camUV = SIMD4<Float>.zero
    var keyRect = SIMD4<Float>.zero
    var keyInfo = SIMD4<Float>.zero
    var capRect = SIMD4<Float>.zero
    var capInfo = SIMD4<Float>.zero
    var shadowA = SIMD4<Float>.zero
    var shadowB = SIMD4<Float>.zero
}

private struct SubSample {
    var view = SIMD4<Float>.zero
    var cursor = SIMD4<Float>.zero
    var extra = SIMD4<Float>.zero
    var rect = SIMD4<Float>.zero
}

public struct FrameStats {
    public var samples: Int
    public init(samples: Int) { self.samples = samples }
}

/// Composes output frames from (raw video, events, settings, edits). Used by both export and the
/// live preview, so they always match.
public final class Renderer {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm

    public private(set) var settings: RenderSettings
    public private(set) var project: GlideProject
    public private(set) var plan: CameraPlan
    public let device: MTLDevice
    public let queue: MTLCommandQueue

    private let source: FrameSource
    private let pipeline: MTLRenderPipelineState
    private let screenSampler: MTLSamplerState
    private let mipSampler: MTLSamplerState
    private let textureCache: CVMetalTextureCache
    private let screenTex: MTLTexture
    private let srcW: Double
    private let srcH: Double
    /// Size of the visible (cropped) part of the recording.
    private var viewW: Double { plan.cropWidth ?? srcW }
    private var viewH: Double { plan.cropHeight ?? srcH }
    private var cursorTextures: [String: MTLTexture] = [:]
    private let placeholderTexture: MTLTexture
    private var bgImage: (path: String, texture: MTLTexture)?
    private var hasScreenFrame = false
    /// Webcam: frames by webcam-file time (= recording time − `webcamStart`).
    private let webcamSource: FrameSource?
    private let webcamStart: Double
    private var webcamTex: MTLTexture?
    /// Keystroke overlay pills (recording time) and their textures by label/size/style.
    private var keyItems: [Keystrokes.Item] = []
    private var keyTextures: [String: MTLTexture] = [:]
    /// Caption cues (recording time) and their textures by cue/word/size/style.
    private var cues: [Captions.Cue] = []
    private var capTextures: [String: MTLTexture] = [:]
    private let maxSamples = 64

    /// `source == nil` → sequential file readers starting at the trim start (export), for the screen
    /// and the webcam. With a `source` (preview), pass `webcamSource` for the webcam (on the webcam
    /// file's own timeline, e.g. a `StreamingFrameSource`) or nil for none.
    public init(project: GlideProject, settings: RenderSettings, source: FrameSource? = nil,
                webcamSource: FrameSource? = nil, device: MTLDevice? = nil) async throws {
        self.project = project
        self.settings = settings
        guard let device = device ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw GlideError.message("Metal is not available")
        }
        self.device = device
        self.queue = queue

        srcW = Double(project.manifest.videoWidth)
        srcH = Double(project.manifest.videoHeight)
        if let source {
            self.source = source
            self.webcamSource = webcamSource
            webcamStart = project.manifest.webcam?.startTime ?? 0
        } else {
            let start = project.edits.range(duration: project.manifest.duration, fps: settings.fps).start
            self.source = try await SourceFrameReader(url: project.screenURL, startTime: start)
            if let cam = project.manifest.webcam, FileManager.default.fileExists(atPath: project.fileURL(cam).path) {
                self.webcamSource = try? await SourceFrameReader(url: project.fileURL(cam), startTime: max(start - cam.startTime, 0))
                webcamStart = cam.startTime
            } else {
                self.webcamSource = nil
                webcamStart = 0
            }
        }
        plan = project.plan(settings: settings)
        keyItems = Keystrokes.items(keys: project.events.keys, shortcutsOnly: settings.keystrokeShortcutsOnly,
                                    speed: project.edits.playbackSpeed)
        cues = Captions.cues(words: project.transcript?.words ?? [], speed: project.edits.playbackSpeed)

        let library = try await device.makeLibrary(source: glideShaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = library.makeFunction(name: "glideVertex")
        pd.fragmentFunction = library.makeFunction(name: "glideFragment")
        pd.colorAttachments[0].pixelFormat = Self.pixelFormat
        pipeline = try await device.makeRenderPipelineState(descriptor: pd)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .nearest
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        screenSampler = device.makeSamplerState(descriptor: sd)!
        sd.mipFilter = .linear
        mipSampler = device.makeSamplerState(descriptor: sd)!

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw GlideError.message("CVMetalTextureCache failed") }
        textureCache = cache

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: project.manifest.videoWidth,
                                                          height: project.manifest.videoHeight, mipmapped: true)
        td.usage = [.shaderRead]
        td.storageMode = .private
        guard let st = device.makeTexture(descriptor: td) else { throw GlideError.message("Texture alloc failed") }
        screenTex = st

        for id in Set(project.events.cursors.map(\.id)) {
            if let tex = try? TextureLoading.premultipliedLinearTexture(url: project.cursorURL(id: id), device: device, queue: queue) {
                cursorTextures[id] = tex
            } else {
                NSLog("Glide: missing cursor sprite \(id)")
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        placeholderTexture = device.makeTexture(descriptor: d)!
        loadBackgroundImageIfNeeded()
    }

    /// Applies new settings and/or edits (cheap: re-plans the camera; reloads a changed background image).
    public func update(settings: RenderSettings? = nil, edits: ProjectEdits? = nil) {
        if let settings { self.settings = settings }
        if let edits { project.edits = edits }
        plan = project.plan(settings: self.settings)
        keyItems = Keystrokes.items(keys: project.events.keys, shortcutsOnly: self.settings.keystrokeShortcutsOnly, speed: speed)
        if edits != nil { updateCues() }
        loadBackgroundImageIfNeeded()
    }

    /// Replaces the captions' transcript (nil = no captions).
    public func setTranscript(_ transcript: Transcript?) {
        project.transcript = transcript
        updateCues()
    }

    private func updateCues() {
        let new = Captions.cues(words: project.transcript?.words ?? [], speed: speed)
        if new != cues { cues = new; capTextures.removeAll() }
    }

    private func loadBackgroundImageIfNeeded() {
        guard settings.background == "image", let path = settings.backgroundImagePath else { return }
        if bgImage?.path == path { return }
        if let tex = try? TextureLoading.premultipliedLinearTexture(url: URL(fileURLWithPath: path), device: device, queue: queue,
                                                                    maxPixelSize: 3840) {
            bgImage = (path, tex)
        }
    }

    // MARK: Timeline

    public var outputRange: (start: Double, end: Double) {
        project.edits.range(duration: project.manifest.duration, fps: settings.fps)
    }
    public var speed: Double { project.edits.playbackSpeed }
    /// Output frames: the trimmed range played at `speed`.
    public var frameCount: Int { Exporter.frameCount(duration: (outputRange.end - outputRange.start) / speed, fps: settings.fps) }
    /// Recording time shown by output frame `index`.
    public func time(forFrame index: Int) -> Double { outputRange.start + Double(index) * speed / settings.fps }

    // MARK: Geometry

    private struct View {
        var originX, originY, k: Double // k = source px per output px
        var cursorOutX, cursorOutY: Double
        /// The recording's rect on the output (px) and the canvas zoom (1 unless `zoomCanvas`).
        var rectX, rectY, rectW, rectH: Double
        var zoom: Double
        /// Canvas point (unzoomed canvas px) at the output's centre.
        var canvasCX, canvasCY: Double
    }

    private func view(at t: Double, _ layout: CanvasLayout) -> View {
        let cam = plan.camera(at: t)
        // Fixed frame: the recording stays in the layout rect, the camera moves inside it.
        let vw = viewW / cam.scale, vh = viewH / cam.scale
        var v = View(originX: cam.centerX - vw / 2, originY: cam.centerY - vh / 2, k: vw / layout.contentWidth,
                     cursorOutX: 0, cursorOutY: 0,
                     rectX: layout.contentX, rectY: layout.contentY, rectW: layout.contentWidth, rectH: layout.contentHeight,
                     zoom: 1, canvasCX: layout.canvasWidth / 2, canvasCY: layout.canvasHeight / 2)
        let m = min(max(cam.canvas, 0), 1)
        if m > 0 {
            // Whole canvas: magnified around the camera centre (mapped onto the unzoomed canvas),
            // kept so the view never leaves the canvas. Blended with the fixed frame by `m`.
            let crop = project.cropRect
            let k0 = viewW / layout.contentWidth
            let s = max(cam.scale, 1)
            let W = layout.canvasWidth, H = layout.canvasHeight
            let hw = W / (2 * s), hh = H / (2 * s)
            let cx = min(max(layout.contentX + (cam.centerX - crop.minX) / k0, hw), W - hw)
            let cy = min(max(layout.contentY + (cam.centerY - crop.minY) / k0, hh), H - hh)
            func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * m }
            v = View(originX: mix(v.originX, crop.minX), originY: mix(v.originY, crop.minY), k: mix(v.k, k0 / s),
                     cursorOutX: 0, cursorOutY: 0,
                     rectX: mix(v.rectX, (layout.contentX - cx) * s + W / 2), rectY: mix(v.rectY, (layout.contentY - cy) * s + H / 2),
                     rectW: mix(v.rectW, layout.contentWidth * s), rectH: mix(v.rectH, layout.contentHeight * s),
                     zoom: mix(1, s), canvasCX: mix(v.canvasCX, cx), canvasCY: mix(v.canvasCY, cy))
        }
        if !plan.cursor.isEmpty {
            let c = plan.cursor(at: t)
            v.cursorOutX = v.rectX + (c.x - v.originX) / v.k
            v.cursorOutY = v.rectY + (c.y - v.originY) / v.k
        }
        return v
    }

    /// Max on-screen displacement (output px) of content or cursor between two views.
    private func motion(_ a: View, _ b: View, _ layout: CanvasLayout) -> Double {
        var m = 0.0
        for (ox, oy) in [(a.rectX, a.rectY), (a.rectX + a.rectW, a.rectY + a.rectH)] {
            // The source point under this output point in `a`, and where `b` shows it.
            let qx = a.originX + (ox - a.rectX) * a.k, qy = a.originY + (oy - a.rectY) * a.k
            let bx = b.rectX + (qx - b.originX) / b.k, by = b.rectY + (qy - b.originY) / b.k
            m = max(m, hypot(bx - ox, by - oy))
        }
        if !plan.cursor.isEmpty && settings.showCursor {
            m = max(m, hypot(b.cursorOutX - a.cursorOutX, b.cursorOutY - a.cursorOutY))
        }
        return m
    }

    private func cursorEvent(at t: Double) -> CursorEvent? {
        let list = project.events.cursors
        guard !list.isEmpty else { return nil }
        var lo = 0, hi = list.count - 1, best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if list[mid].t <= t { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return list[best]
    }

    // MARK: Webcam

    /// Uploads the webcam frame for recording time `t` (if it changed) and returns the texture.
    private func uploadWebcamFrame(at t: Double, commandBuffer cb: MTLCommandBuffer) -> MTLTexture? {
        guard let webcamSource, let f = webcamSource.frame(at: t - webcamStart) else { return nil }
        let w = CVPixelBufferGetWidth(f.pb), h = CVPixelBufferGetHeight(f.pb)
        if webcamTex == nil || webcamTex!.width != w || webcamTex!.height != h {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: true)
            td.usage = [.shaderRead]
            td.storageMode = .private
            webcamTex = device.makeTexture(descriptor: td)
        } else if !f.changed {
            return webcamTex
        }
        guard let tex = webcamTex else { return nil }
        var cv: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, f.pb, nil, .bgra8Unorm_srgb, w, h, 0, &cv)
        guard let cv, let src = CVMetalTextureGetTexture(cv), let blit = cb.makeBlitCommandEncoder() else { return tex }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: tex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: tex)
        blit.endEncoding()
        cb.addCompletedHandler { _ in _ = cv }
        return tex
    }

    // MARK: Encoding

    /// Renders output frame `index` (recording time = trim start + index × speed / fps) into a BGRA pixel buffer, synchronously.
    @discardableResult
    public func renderFrame(index: Int, into pixelBuffer: CVPixelBuffer) throws -> FrameStats {
        let (cb, stats) = try encodeFrame(index: index, into: pixelBuffer)
        cb.waitUntilCompleted()
        if let err = cb.error { throw err }
        return stats
    }

    /// Encodes and commits frame `index` into `pixelBuffer` without waiting. Commands on one queue
    /// execute in order, so several frames may be in flight.
    public func encodeFrame(index: Int, into pixelBuffer: CVPixelBuffer) throws -> (MTLCommandBuffer, FrameStats) {
        try encode(time: time(forFrame: index), into: pixelBuffer, seed: index)
    }

    /// Renders recording time `t` into a pixel buffer synchronously (stills, tests).
    @discardableResult
    public func render(time t: Double, into pixelBuffer: CVPixelBuffer) throws -> FrameStats {
        let (cb, stats) = try encode(time: t, into: pixelBuffer, seed: 0)
        cb.waitUntilCompleted()
        if let err = cb.error { throw err }
        return stats
    }

    private func encode(time t: Double, into pixelBuffer: CVPixelBuffer, seed: Int) throws -> (MTLCommandBuffer, FrameStats) {
        let W = CVPixelBufferGetWidth(pixelBuffer), H = CVPixelBufferGetHeight(pixelBuffer)
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pixelBuffer, nil, Self.pixelFormat, W, H, 0, &cvTex)
        guard let cvTex, let target = CVMetalTextureGetTexture(cvTex) else { throw GlideError.message("Output texture failed") }
        guard let cb = queue.makeCommandBuffer() else { throw GlideError.message("No command buffer") }
        let stats = try encode(time: t, into: target, commandBuffer: cb, seed: seed)
        cb.addCompletedHandler { _ in _ = cvTex }
        cb.commit()
        return (cb, stats)
    }

    /// Encodes one composed frame at recording time `t` into `target` (any size; the layout adapts,
    /// so a preview at window size matches the export at output size).
    @discardableResult
    public func encode(time t: Double, into target: MTLTexture, commandBuffer cb: MTLCommandBuffer, seed: Int = 0) throws -> FrameStats {
        let W = Double(target.width), H = Double(target.height)
        let layout = CanvasLayout.compute(canvasWidth: W, canvasHeight: H, inset: settings.inset, sourceWidth: viewW, sourceHeight: viewH)
        let ls = min(W, H) / 1080.0

        // Upload a new source frame if the video advanced.
        if let f = source.frame(at: t), f.changed || !hasScreenFrame {
            var srcCV: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, f.pb, nil, .bgra8Unorm_srgb,
                                                      CVPixelBufferGetWidth(f.pb), CVPixelBufferGetHeight(f.pb), 0, &srcCV)
            if let srcCV, let srcTex = CVMetalTextureGetTexture(srcCV), let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: srcTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: min(srcTex.width, screenTex.width), height: min(srcTex.height, screenTex.height), depth: 1),
                          to: screenTex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.generateMipmaps(for: screenTex)
                blit.endEncoding()
                cb.addCompletedHandler { _ in _ = srcCV }
                hasScreenFrame = true
            }
        }

        let cam = settings.showWebcam ? uploadWebcamFrame(at: t, commandBuffer: cb) : nil

        // Shutter sub-samples. The shutter is open for a fraction of an *output* frame, which spans
        // `speed / fps` seconds of recording time.
        let shutter = settings.motionBlur ? settings.shutterAngle / 360.0 / settings.fps * speed : 0
        var n = 1
        if shutter > 0 && settings.blurSamples > 1 {
            let m = motion(view(at: t - shutter / 2, layout), view(at: t + shutter / 2, layout), layout)
            // Skip blur when nothing moves; otherwise use enough samples for ≤ ~0.75 px spacing, capped.
            if m >= 0.25 { n = min(max(Int((m / 0.75).rounded(.up)) + 1, 2), min(settings.blurSamples, maxSamples)) }
        }

        let cursorEv = settings.showCursor && !plan.cursor.isEmpty ? cursorEvent(at: t) : nil
        let cursorTex = cursorEv.flatMap { cursorTextures[$0.id] }
        let maxLevel = Double(screenTex.mipmapLevelCount - 1)

        var subs = [SubSample](repeating: SubSample(), count: n)
        for i in 0..<n {
            let ti = n == 1 ? t : t + (Double(i) / Double(n - 1) - 0.5) * shutter
            let v = view(at: ti, layout)
            var s = SubSample()
            s.view = SIMD4(Float(v.originX), Float(v.originY), Float(v.k), Float(log2(v.k)))
            s.rect = SIMD4(Float(v.rectX), Float(v.rectY), Float(v.rectW), Float(v.rectH))
            s.extra.y = Float(v.zoom)
            if let ev = cursorEv, let tex = cursorTex {
                let size = settings.cursorScale / v.k // output px per sprite source px
                let w = ev.w * size, h = ev.h * size
                s.cursor = SIMD4(Float(v.cursorOutX - ev.hotspotX * size), Float(v.cursorOutY - ev.hotspotY * size), Float(w), Float(h))
                s.extra.x = Float(log2(Double(tex.width) / max(w, 1)))
            }
            subs[i] = s
        }

        var u = Uniforms()
        let mid = view(at: t, layout)
        u.canvas = SIMD4(Float(W), Float(H), Float(seed % 1024), 0)
        u.zoom = SIMD4(Float(mid.zoom), Float(mid.canvasCX), Float(mid.canvasCY), 0)
        u.content = SIMD4(Float(layout.contentX), Float(layout.contentY), Float(layout.contentWidth), Float(layout.contentHeight))
        u.look = SIMD4(Float(settings.cornerRadius * ls), 0, 0, 0)
        let shadow = FrameShadow(name: settings.shadowStyle).layers
        func shadowLayer(_ l: FrameShadow.Layer) -> SIMD4<Float> {
            let k = ls * max(settings.shadowSize, 0)
            return SIMD4(Float(l.dx * k), Float(l.dy * k), Float(max(l.blur * k, 0.5)),
                         Float(min(max(l.opacity * settings.shadowIntensity, 0), 1)))
        }
        u.shadowA = shadowLayer(shadow.contact)
        u.shadowB = shadowLayer(shadow.ambient)
        let preset = BackgroundPreset.named(settings.background)
        let bg = settings.background == "image" ? bgImage?.texture : nil
        u.bgBase = SIMD4(Float(preset.base.0), Float(preset.base.1), Float(preset.base.2), bg != nil ? 1 : 0)
        var blobs = [SIMD4<Float>](repeating: .zero, count: 4), colors = [SIMD4<Float>](repeating: .zero, count: 4)
        if preset.isLinear {
            // Linear: bgBlob[i] = (stop position, direction x, direction y, 0), bgBlobColor[i] = rgb.
            u.bgInfo = SIMD4(Float(preset.stops.count), Float(preset.grain), Float(ls), 1)
            let d = preset.direction, n = preset.stops.count
            for (i, c) in preset.stops.enumerated() {
                blobs[i] = SIMD4(Float(n > 1 ? Double(i) / Double(n - 1) : 0), Float(d.x), Float(d.y), 0)
                colors[i] = SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
            }
        } else {
            u.bgInfo = SIMD4(Float(preset.blobs.count), Float(preset.grain), Float(ls), 0)
            for (i, b) in preset.blobs.enumerated() {
                blobs[i] = SIMD4(Float(b.x), Float(b.y), Float(b.radius), 0)
                colors[i] = SIMD4(Float(b.color.0), Float(b.color.1), Float(b.color.2), Float(b.strength))
            }
        }
        u.bgBlob = (blobs[0], blobs[1], blobs[2], blobs[3])
        u.bgBlobColor = (colors[0], colors[1], colors[2], colors[3])
        if let bg {
            // uv = p * xy + zw, covering the canvas.
            let ia = Double(bg.width) / Double(bg.height), ca = W / H
            if ia > ca {
                let sx = H * ia
                u.bgXform = SIMD4(Float(1 / sx), Float(1 / H), Float((sx - W) / 2 / sx), 0)
            } else {
                let sy = W / ia
                u.bgXform = SIMD4(Float(1 / W), Float(1 / sy), 0, Float((sy - H) / 2 / sy))
            }
        }
        u.src = SIMD4(Float(srcW), Float(srcH), Float(maxLevel), Float(n))
        u.cursorInfo = SIMD4(cursorTex != nil ? 1 : 0, Float(project.manifest.source?.cornerRadius ?? 0),
                             Float(settings.sharpenUpscaled), 0)

        // Click ripples (frame time only; not motion-blurred).
        if settings.clickRipple {
            let center = mid
            var ripples: [SIMD4<Float>] = []
            let life = 0.45 * speed // 0.45 s of output time
            for c in project.events.clicks where c.phase == "down" && t >= c.t && t - c.t < life {
                let p = (t - c.t) / life
                let ox = center.rectX + (c.x - center.originX) / center.k
                let oy = center.rectY + (c.y - center.originY) / center.k
                let radius = (8 + 34 * (1 - pow(1 - p, 3))) * project.manifest.scaleFactor / center.k
                ripples.append(SIMD4(Float(ox), Float(oy), Float(radius), Float(0.6 * (1 - p) * (1 - p))))
                if ripples.count == 4 { break }
            }
            withUnsafeMutableBytes(of: &u.ripple) { raw in
                for (i, r) in ripples.enumerated() { raw.storeBytes(of: r, toByteOffset: i * MemoryLayout<SIMD4<Float>>.stride, as: SIMD4<Float>.self) }
            }
            u.rippleInfo = SIMD4(Float(ripples.count), Float(3 * ls), 0, 0)
        }

        if let cam {
            // Bubble size/position in output px; shrinks while zoomed in.
            let side = min(W, H)
            let zoom = plan.camera(at: t).scale
            let shrink = settings.webcamShrinkOnZoom ? 1 - 0.35 * min(max(zoom - 1, 0), 1) : 1
            let h = settings.webcamSize * side * shrink
            let aspect = settings.webcamShape == "landscape" ? 16.0 / 9.0 : 1.0
            let w = h * aspect
            let m = settings.webcamMargin * side
            let left = settings.webcamPosition.hasSuffix("Left"), top = settings.webcamPosition.hasPrefix("top")
            let x = left ? m : W - m - w, y = top ? m : H - m - h
            u.camRect = SIMD4(Float(x), Float(y), Float(w), Float(h))
            let radius = switch settings.webcamShape {
            case "circle": h / 2
            case "squircle": -1.0 // the shader draws a superellipse
            default: h * 0.16
            }
            u.camInfo = SIMD4(1, Float(radius), Float(28 * ls), Float(0.45))
            // Centre crop of the camera image to the bubble's aspect.
            let ca = Double(cam.width) / Double(cam.height)
            var du = 1.0, dv = 1.0
            if ca > aspect { du = aspect / ca } else { dv = ca / aspect }
            var u0 = (1 - du) / 2
            if settings.webcamMirror { u0 += du; du = -du }
            u.camUV = SIMD4(Float(u0), Float((1 - dv) / 2), Float(du), Float(dv))
        }

        // Caption, centred near the bottom (or top) edge; the keystroke pill moves clear of it.
        var capTex: MTLTexture?
        var capSpace = (top: 0.0, bottom: 0.0)
        if settings.showCaptions, let st = Captions.state(at: t, cues: cues, speed: speed), st.alpha > 0.002 {
            let fontPx = (44 * ls * settings.captionSize).rounded()
            let light = settings.captionStyle == "light"
            let hl = settings.captionHighlight ? st.word : -1
            let maxW = (0.86 * W).rounded()
            let cacheKey = "\(st.index)|\(hl)|\(fontPx)|\(light)|\(maxW)"
            if capTextures[cacheKey] == nil {
                if capTextures.count > 64 { capTextures.removeAll() }
                capTextures[cacheKey] = CaptionImage.makeTexture(words: cues[st.index].words.map(\.text), spoken: hl >= 0 ? hl : nil,
                                                                 fontPx: fontPx, maxWidth: maxW, light: light, device: device)
            }
            if let tex = capTextures[cacheKey] {
                let w = Double(tex.width), h = Double(tex.height)
                let pad = CaptionImage.shadowPad * fontPx
                let edge = 0.05 * min(W, H) - pad // gap between the canvas edge and the pill
                let top = settings.captionPosition == "top"
                let y = top ? edge : H - edge - h
                u.capRect = SIMD4(Float((W - w) / 2), Float(y), Float(w), Float(h))
                u.capInfo = SIMD4(1, Float(st.alpha), 0, 0)
                capTex = tex
                let used = (edge + h - pad) * st.alpha // canvas edge to the pill's far side
                if top { capSpace.top = used } else { capSpace.bottom = used }
            }
        }

        // Keystroke pill, centred at the bottom (or top), popping in and fading out.
        var keyTex: MTLTexture?
        if settings.showKeystrokes, let st = Keystrokes.state(at: t, items: keyItems, speed: speed), st.alpha > 0.002 {
            let fontPx = (22 * ls * settings.keystrokeSize).rounded()
            let style = settings.keystrokeStyle == "light"
            let cacheKey = "\(st.label)|\(fontPx)|\(style)"
            if keyTextures[cacheKey] == nil {
                if keyTextures.count > 48 { keyTextures.removeAll() }
                keyTextures[cacheKey] = KeystrokeImage.makeTexture(label: st.label, fontPx: fontPx, light: style, device: device)
            }
            if let tex = keyTextures[cacheKey] {
                let w = Double(tex.width) * st.scale, h = Double(tex.height) * st.scale
                // Centred near the bottom (or top) edge of the whole canvas. The texture includes
                // shadow padding of 0.9 × font size around the pill.
                let edge = 0.035 * min(W, H) - 0.9 * fontPx
                let half = Double(tex.height) / 2
                let gap = 0.015 * min(W, H)
                let above = settings.keystrokePosition == "top" ? capSpace.top : capSpace.bottom
                // The pill's visible edge sits 0.035 × the short side from the canvas edge; above a caption, it clears it by `gap`.
                let shift = above > 0 ? above + gap - 0.035 * min(W, H) : 0
                let cy = settings.keystrokePosition == "top" ? edge + half + max(shift, 0) : H - edge - half - max(shift, 0)
                let cx = W / 2
                u.keyRect = SIMD4(Float(cx - w / 2), Float(cy - h / 2), Float(w), Float(h))
                u.keyInfo = SIMD4(1, Float(st.alpha), 0, 0)
                keyTex = tex
            }
        }

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { throw GlideError.message("No render encoder") }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        subs.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        enc.setFragmentTexture(screenTex, index: 0)
        enc.setFragmentTexture(cursorTex ?? placeholderTexture, index: 1)
        enc.setFragmentTexture(bg ?? placeholderTexture, index: 2)
        enc.setFragmentTexture(cam ?? placeholderTexture, index: 3)
        enc.setFragmentTexture(keyTex ?? placeholderTexture, index: 4)
        enc.setFragmentTexture(capTex ?? placeholderTexture, index: 5)
        enc.setFragmentSamplerState(screenSampler, index: 0)
        enc.setFragmentSamplerState(mipSampler, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return FrameStats(samples: n)
    }
}
