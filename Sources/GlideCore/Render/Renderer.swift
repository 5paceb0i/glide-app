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

    public static func compute(settings s: RenderSettings, sourceWidth: Double, sourceHeight: Double) -> CanvasLayout {
        let W = Double(s.outputWidth), H = Double(s.outputHeight)
        let inset = s.inset * min(W, H)
        let availW = max(W - 2 * inset, 1), availH = max(H - 2 * inset, 1)
        let aspect = sourceWidth / sourceHeight
        var w = availW, h = availW / aspect
        if h > availH { h = availH; w = availH * aspect }
        return CanvasLayout(canvasWidth: W, canvasHeight: H, contentX: (W - w) / 2, contentY: (H - h) / 2,
                            contentWidth: w, contentHeight: h)
    }
}

// Mirrors the Metal structs (all float4 → identical layout).
private struct Uniforms {
    var canvas = SIMD4<Float>.zero
    var content = SIMD4<Float>.zero
    var look = SIMD4<Float>.zero
    var bgFrom = SIMD4<Float>.zero
    var bgTo = SIMD4<Float>.zero
    var bgXform = SIMD4<Float>.zero
    var src = SIMD4<Float>.zero
    var cursorInfo = SIMD4<Float>.zero
    var ripple: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var rippleInfo = SIMD4<Float>.zero
}

private struct SubSample {
    var view = SIMD4<Float>.zero
    var cursor = SIMD4<Float>.zero
    var extra = SIMD4<Float>.zero
}

public struct FrameStats {
    public var samples: Int
    public init(samples: Int) { self.samples = samples }
}

/// Renders output frames from (raw video, events, settings). Frames must be requested in
/// non-decreasing time order (the source video is decoded sequentially).
public final class Renderer {
    public let settings: RenderSettings
    public let plan: CameraPlan
    public let layout: CanvasLayout
    public let duration: Double
    public let device: MTLDevice

    private let project: GlideProject
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let screenSampler: MTLSamplerState
    private let mipSampler: MTLSamplerState
    private let textureCache: CVMetalTextureCache
    private let source: SourceFrameReader
    private let screenTex: MTLTexture
    private let srcW: Double
    private let srcH: Double
    private var cursorTextures: [String: MTLTexture] = [:]
    private let bgTexture: MTLTexture
    private var bgXform = SIMD4<Float>(0, 0, 0, 0)
    private let useBackgroundImage: Bool
    private let maxSamples = 64

    public init(project: GlideProject, settings: RenderSettings) async throws {
        self.project = project
        self.settings = settings
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw GlideError.message("Metal is not available")
        }
        self.device = device
        self.queue = queue

        source = try await SourceFrameReader(url: project.screenURL)
        srcW = Double(source.width); srcH = Double(source.height)
        duration = project.manifest.duration
        plan = CameraPlanner.plan(events: project.events, screenWidth: srcW, screenHeight: srcH,
                                  duration: duration, settings: settings)
        layout = CanvasLayout.compute(settings: settings, sourceWidth: srcW, sourceHeight: srcH)

        let library = try await device.makeLibrary(source: glideShaderSource, options: nil)
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = library.makeFunction(name: "glideVertex")
        pd.fragmentFunction = library.makeFunction(name: "glideFragment")
        pd.colorAttachments[0].pixelFormat = .bgra8Unorm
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

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: source.width,
                                                          height: source.height, mipmapped: true)
        td.usage = [.shaderRead]
        td.storageMode = .private
        guard let st = device.makeTexture(descriptor: td) else { throw GlideError.message("Texture alloc failed") }
        screenTex = st

        for id in Set(project.events.cursors.map(\.id)) {
            let url = project.cursorURL(id: id)
            if let tex = try? TextureLoading.premultipliedLinearTexture(url: url, device: device, queue: queue) {
                cursorTextures[id] = tex
            } else {
                NSLog("Glide: missing cursor sprite \(id)")
            }
        }

        // Background: optional image (cover-fit), else a 1×1 placeholder and a gradient preset.
        var bg: MTLTexture?
        if settings.background == "image", let path = settings.backgroundImagePath,
           let tex = try? TextureLoading.premultipliedLinearTexture(url: URL(fileURLWithPath: path), device: device, queue: queue) {
            bg = tex
            let W = layout.canvasWidth, H = layout.canvasHeight
            let ia = Double(tex.width) / Double(tex.height), ca = W / H
            // uv = p * xy + zw, covering the canvas.
            if ia > ca { // image wider: crop sides
                let sx = (H * ia)
                bgXform = SIMD4(Float(1 / sx), Float(1 / H), Float((sx - W) / 2 / sx), 0)
            } else {
                let sy = W / ia
                bgXform = SIMD4(Float(1 / W), Float(1 / sy), 0, Float((sy - H) / 2 / sy))
            }
        }
        useBackgroundImage = bg != nil
        if let bg { bgTexture = bg } else {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
            bgTexture = device.makeTexture(descriptor: d)!
        }
    }

    public var frameCount: Int { Exporter.frameCount(duration: duration, fps: settings.fps) }

    // MARK: Per-frame geometry

    private struct View {
        var originX, originY, k: Double // k = source px per output px
        var cursorOutX, cursorOutY: Double
    }

    private func view(at t: Double) -> View {
        let cam = plan.camera.sample(at: t)
        let vw = srcW / cam.scale, vh = srcH / cam.scale
        let ox = cam.centerX - vw / 2, oy = cam.centerY - vh / 2
        let k = vw / layout.contentWidth
        var cxo = 0.0, cyo = 0.0
        if !plan.cursor.isEmpty {
            let c = plan.cursor.sample(at: t)
            cxo = layout.contentX + (c.x - ox) / k
            cyo = layout.contentY + (c.y - oy) / k
        }
        return View(originX: ox, originY: oy, k: k, cursorOutX: cxo, cursorOutY: cyo)
    }

    /// Max on-screen displacement (output px) of content or cursor between two views.
    private func motion(_ a: View, _ b: View) -> Double {
        var m = 0.0
        // Track the viewport corners of `a` as seen through `b`.
        let corners = [(a.originX, a.originY), (a.originX + layout.contentWidth * a.k, a.originY + layout.contentHeight * a.k)]
        for (qx, qy) in corners {
            let ax = (qx - a.originX) / a.k, ay = (qy - a.originY) / a.k
            let bx = (qx - b.originX) / b.k, by = (qy - b.originY) / b.k
            m = max(m, hypot(bx - ax, by - ay))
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

    // MARK: Render

    /// Renders output frame `index` (time = index / fps) into a BGRA pixel buffer.
    @discardableResult
    public func renderFrame(index: Int, into pixelBuffer: CVPixelBuffer) throws -> FrameStats {
        let (cb, stats) = try encodeFrame(index: index, into: pixelBuffer)
        cb.waitUntilCompleted()
        if let err = cb.error { throw err }
        return stats
    }

    /// Encodes and commits frame `index` without waiting. The pixel buffer is complete once the
    /// returned command buffer has completed. Commands on one queue execute in order, so several
    /// frames may be in flight.
    public func encodeFrame(index: Int, into pixelBuffer: CVPixelBuffer) throws -> (MTLCommandBuffer, FrameStats) {
        let t = Double(index) / settings.fps
        let W = CVPixelBufferGetWidth(pixelBuffer), H = CVPixelBufferGetHeight(pixelBuffer)

        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pixelBuffer, nil, .bgra8Unorm, W, H, 0, &cvTex)
        guard let cvTex, let target = CVMetalTextureGetTexture(cvTex) else { throw GlideError.message("Output texture failed") }

        guard let cb = queue.makeCommandBuffer() else { throw GlideError.message("No command buffer") }

        // Upload a new source frame if the video advanced.
        var srcCV: CVMetalTexture?
        if let f = source.frame(at: t), f.changed {
            CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, f.pb, nil, .bgra8Unorm_srgb,
                                                      CVPixelBufferGetWidth(f.pb), CVPixelBufferGetHeight(f.pb), 0, &srcCV)
            if let srcCV, let srcTex = CVMetalTextureGetTexture(srcCV), let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: srcTex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: min(srcTex.width, screenTex.width), height: min(srcTex.height, screenTex.height), depth: 1),
                          to: screenTex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.generateMipmaps(for: screenTex)
                blit.endEncoding()
            }
        }

        // Shutter sub-samples.
        let shutter = settings.motionBlur ? settings.shutterAngle / 360.0 / settings.fps : 0
        var n = 1
        if shutter > 0 && settings.blurSamples > 1 {
            let m = motion(view(at: t - shutter / 2), view(at: t + shutter / 2))
            // Skip blur when nothing moves; otherwise use enough samples for ≤ ~0.75 px spacing, capped.
            if m >= 0.25 { n = min(max(Int((m / 0.75).rounded(.up)) + 1, 2), min(settings.blurSamples, maxSamples)) }
        }

        let cursorEv = settings.showCursor && !plan.cursor.isEmpty ? cursorEvent(at: t) : nil
        let cursorTex = cursorEv.flatMap { cursorTextures[$0.id] }
        let maxLevel = Double(screenTex.mipmapLevelCount - 1)

        var subs = [SubSample](repeating: SubSample(), count: n)
        for i in 0..<n {
            let ti = n == 1 ? t : t + (Double(i) / Double(n - 1) - 0.5) * shutter
            let v = view(at: ti)
            var s = SubSample()
            s.view = SIMD4(Float(v.originX), Float(v.originY), Float(v.k), Float(log2(v.k)))
            if let ev = cursorEv, let tex = cursorTex {
                let size = settings.cursorScale / v.k // output px per sprite source px
                let w = ev.w * size, h = ev.h * size
                s.cursor = SIMD4(Float(v.cursorOutX - ev.hotspotX * size), Float(v.cursorOutY - ev.hotspotY * size), Float(w), Float(h))
                s.extra.x = Float(log2(Double(tex.width) / max(w, 1)))
            }
            subs[i] = s
        }

        var u = Uniforms()
        u.canvas = SIMD4(Float(W), Float(H), Float(index % 1024), 0)
        let sx = Double(W) / layout.canvasWidth // in case the buffer is not the settings size
        u.content = SIMD4(Float(layout.contentX * sx), Float(layout.contentY * sx), Float(layout.contentWidth * sx), Float(layout.contentHeight * sx))
        let ls = settings.lookScale
        u.look = SIMD4(Float(settings.cornerRadius * ls), Float(settings.shadowRadius * ls), Float(settings.shadowOpacity),
                       Float(settings.shadowRadius * ls * 0.3))
        let preset = BackgroundPreset.named(settings.background)
        u.bgFrom = SIMD4(Float(preset.from.0), Float(preset.from.1), Float(preset.from.2), useBackgroundImage ? 1 : 0)
        u.bgTo = SIMD4(Float(preset.to.0), Float(preset.to.1), Float(preset.to.2), 0)
        u.bgXform = bgXform
        u.src = SIMD4(Float(srcW), Float(srcH), Float(maxLevel), Float(n))
        u.cursorInfo = SIMD4(cursorTex != nil ? 1 : 0, 0, 0, 0)

        // Click ripples (frame time only; not motion-blurred).
        if settings.clickRipple {
            let center = view(at: t)
            var ripples: [SIMD4<Float>] = []
            let life = 0.45
            for c in project.events.clicks where c.phase == "down" && t >= c.t && t - c.t < life {
                let p = (t - c.t) / life
                let ox = layout.contentX + (c.x - center.originX) / center.k
                let oy = layout.contentY + (c.y - center.originY) / center.k
                let radius = (8 + 34 * (1 - pow(1 - p, 3))) * project.manifest.scaleFactor / center.k
                ripples.append(SIMD4(Float(ox), Float(oy), Float(radius), Float(0.6 * (1 - p) * (1 - p))))
                if ripples.count == 4 { break }
            }
            withUnsafeMutableBytes(of: &u.ripple) { raw in
                for (i, r) in ripples.enumerated() { raw.storeBytes(of: r, toByteOffset: i * MemoryLayout<SIMD4<Float>>.stride, as: SIMD4<Float>.self) }
            }
            u.rippleInfo = SIMD4(Float(ripples.count), Float(3 * ls), 0, 0)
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
        enc.setFragmentTexture(cursorTex ?? bgTexture, index: 1)
        enc.setFragmentTexture(bgTexture, index: 2)
        enc.setFragmentSamplerState(screenSampler, index: 0)
        enc.setFragmentSamplerState(mipSampler, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        // Keep the CoreVideo-backed textures alive until the GPU is done with them.
        cb.addCompletedHandler { _ in _ = cvTex; _ = srcCV }
        cb.commit()
        return (cb, FrameStats(samples: n))
    }
}
