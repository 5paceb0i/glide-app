import CoreGraphics
import ImageIO
import Metal

enum TextureLoading {
    /// Loads an image as a mipmapped rgba16Float texture holding *premultiplied linear* color, which
    /// is what correct filtering and compositing of anti-aliased sprite edges needs.
    /// `maxPixelSize` downsamples big images (e.g. 6K wallpapers) while decoding.
    static func premultipliedLinearTexture(url: URL, device: MTLDevice, queue: MTLCommandQueue,
                                           maxPixelSize: Int? = nil) throws -> MTLTexture {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw GlideError.message("Cannot load image \(url.lastPathComponent)")
        }
        var image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        if let maxPixelSize, let img = image, max(img.width, img.height) > maxPixelSize {
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }
        guard let image else { throw GlideError.message("Cannot load image \(url.lastPathComponent)") }
        return try premultipliedLinearTexture(image: image, device: device, queue: queue)
    }

    static func premultipliedLinearTexture(image: CGImage, device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let w = image.width, h = image.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw GlideError.message("Cannot create bitmap context")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        func lin(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
        var half = [Float16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = Float(rgba[i * 4 + 3]) / 255
            var r: Float = 0, g: Float = 0, b: Float = 0
            if a > 0 {
                // Un-premultiply (gamma space), linearize, re-premultiply (linear space).
                r = lin(min(Float(rgba[i * 4 + 0]) / 255 / a, 1)) * a
                g = lin(min(Float(rgba[i * 4 + 1]) / 255 / a, 1)) * a
                b = lin(min(Float(rgba[i * 4 + 2]) / 255 / a, 1)) * a
            }
            half[i * 4 + 0] = Float16(r); half[i * 4 + 1] = Float16(g)
            half[i * 4 + 2] = Float16(b); half[i * 4 + 3] = Float16(a)
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { throw GlideError.message("Texture alloc failed") }
        half.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8) }
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        return tex
    }
}
