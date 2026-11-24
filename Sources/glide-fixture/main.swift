import AppKit
import AVFoundation
import CoreVideo
import Foundation
import GlideCore

// glide-fixture <out-dir.glide> [--duration 13]
// Generates a synthetic project: 2880×1800 variable-frame-rate video (grid, text at several sizes,
// fine line patterns, ticking clocks) plus a scripted event log (mouse paths, clicks, typing, scroll).

let W = 2880, H = 1800
let scaleFactor = 2.0

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
guard let outPath = args.first, !outPath.hasPrefix("-") else {
    FileHandle.standardError.write("usage: glide-fixture <out-dir.glide> [--duration seconds] [--audio] [--webcam]\n".data(using: .utf8)!)
    exit(2)
}
var duration = 13.0
if let i = args.firstIndex(of: "--duration"), i + 1 < args.count, let d = Double(args[i + 1]) { duration = d }
let outURL = URL(fileURLWithPath: outPath)
let withAudio = args.contains("--audio")
let withWebcam = args.contains("--webcam")

/// Synthetic webcam: 1280×720 @ 30 fps, a gradient with an "R" (to see mirroring) and a dot moving
/// left → right over the whole recording.
func writeWebcam(to url: URL, length: Double) throws {
    let w = 1280, h = 720
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoColorPropertiesKey: ColorTags.videoColorProperties,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: RawVideoFormat.bgraBufferAttributes(width: w, height: h))
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? GlideError.message("webcam writer") }
    writer.startSession(atSourceTime: .zero)
    let n = Int(length * 30)
    for i in 0..<n {
        var pbOut: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pbOut)
        let pb = pbOut!
        CVPixelBufferLockBaseAddress(pb, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                              colors: [CGColor(red: 0.2, green: 0.5, blue: 0.3, alpha: 1), CGColor(red: 0.9, green: 0.8, blue: 0.5, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "R", attributes: [.font: NSFont.systemFont(ofSize: 420, weight: .black),
                                                     .foregroundColor: NSColor.white]).draw(at: CGPoint(x: 500, y: 120))
        NSGraphicsContext.current = nil
        let x = 200 + Double(w - 400) * Double(i) / Double(n)
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.2, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: x - 40, y: 560, width: 80, height: 80))
        CVPixelBufferUnlockBaseAddress(pb, [])
        ColorTags.apply709(pb)
        while !input.isReadyForMoreMediaData { usleep(1000) }
        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(n), timescale: 30))
    let sema = DispatchSemaphore(value: 0)
    writer.finishWriting { sema.signal() }
    sema.wait()
    if writer.status != .completed { throw writer.error ?? GlideError.message("webcam finish") }
}

/// Writes a 48 kHz stereo 16-bit CAF of `length` seconds from a sample function.
func writeTone(to url: URL, length: Double, _ f: (Double) -> Double) throws {
    let rate = 48_000.0
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ], commonFormat: .pcmFormatFloat32, interleaved: false)
    let n = Int(length * rate)
    let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
    buf.frameLength = AVAudioFrameCount(n)
    for i in 0..<n {
        let v = Float(f(Double(i) / rate))
        buf.floatChannelData![0][i] = v
        buf.floatChannelData![1][i] = v
    }
    try file.write(from: buf)
}

// MARK: - Layout (source pixels, top-left origin)

struct Box { var x, y, w, h: Double; var cx: Double { x + w / 2 }; var cy: Double { y + h / 2 } }
let buttonA = Box(x: 600, y: 400, w: 320, h: 90)
let field = Box(x: 600, y: 560, w: 700, h: 80)
let buttonB = Box(x: 2400, y: 1500, w: 320, h: 90)
let buttonC = Box(x: 1280, y: 855, w: 320, h: 90)
let typedText = "Hello Glide, crisp text at every zoom level."

// MARK: - Deterministic RNG

struct LCG {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

// MARK: - Event script

func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }

struct Move { var t0, t1: Double; var x0, y0, x1, y1: Double }
let start = (x: 1440.0, y: 1100.0)
let fieldClick1 = (x: field.x + 300, y: field.cy)
let fieldClick2 = (x: field.x + 560, y: field.cy)
let moves: [Move] = [
    Move(t0: 1.0, t1: 1.9, x0: start.x, y0: start.y, x1: buttonA.cx, y1: buttonA.cy),
    Move(t0: 2.2, t1: 2.5, x0: buttonA.cx, y0: buttonA.cy, x1: fieldClick1.x, y1: fieldClick1.y),
    Move(t0: 4.0, t1: 4.25, x0: fieldClick1.x, y0: fieldClick1.y, x1: fieldClick2.x, y1: fieldClick2.y),
    Move(t0: 4.6, t1: 5.8, x0: fieldClick2.x, y0: fieldClick2.y, x1: buttonB.cx, y1: buttonB.cy),
    Move(t0: 10.0, t1: 11.0, x0: buttonB.cx, y0: buttonB.cy, x1: buttonC.cx, y1: buttonC.cy),
]

func mousePosition(at t: Double) -> (Double, Double) {
    var p = start
    for m in moves {
        if t >= m.t1 { p = (m.x1, m.y1) }
        else if t > m.t0 {
            let u = ease((t - m.t0) / (m.t1 - m.t0))
            // A gentle arc so paths are not perfectly straight.
            let arc = sin(u * .pi) * 0.08 * hypot(m.x1 - m.x0, m.y1 - m.y0)
            let nx = -(m.y1 - m.y0), ny = m.x1 - m.x0
            let nl = max(hypot(nx, ny), 1)
            return (m.x0 + (m.x1 - m.x0) * u + nx / nl * arc, m.y0 + (m.y1 - m.y0) * u + ny / nl * arc)
        } else { break }
    }
    return p
}

var events = EventLog()
var rng = LCG(state: 42)
var t = 0.0
while t <= duration {
    var (x, y) = mousePosition(at: t)
    // Small hand jitter while moving.
    let moving = moves.contains { t > $0.t0 && t < $0.t1 }
    if moving { x += (rng.next() - 0.5) * 3; y += (rng.next() - 0.5) * 3 }
    events.mouse.append(MouseEvent(t: t, x: x, y: y))
    t += 1.0 / 120.0
}
func click(_ t: Double, _ x: Double, _ y: Double) {
    events.clicks.append(ClickEvent(t: t, x: x, y: y, button: "left", phase: "down"))
    events.clicks.append(ClickEvent(t: t + 0.08, x: x, y: y, button: "left", phase: "up"))
}
click(2.0, buttonA.cx, buttonA.cy)
click(2.6, fieldClick1.x, fieldClick1.y)
var typeTimes: [Double] = []
var kt = 2.8
for _ in typedText { typeTimes.append(kt); kt += 0.03 + rng.next() * 0.04 }
for tt in typeTimes where tt < 4.0 { events.keys.append(KeyEvent(t: tt, kind: "char")) }
click(4.3, fieldClick2.x, fieldClick2.y)
click(6.0, buttonB.cx, buttonB.cy)
var st = 6.6
while st < 7.4 { events.scrolls.append(ScrollEvent(t: st, x: buttonB.cx, y: buttonB.cy, dx: 0, dy: -8)); st += 1.0 / 30.0 }
click(11.3, buttonC.cx, buttonC.cy)
events.focusRects = [
    FocusRect(t: 2.0, x: buttonA.x, y: buttonA.y, w: buttonA.w, h: buttonA.h),
    FocusRect(t: 6.0, x: buttonB.x, y: buttonB.y, w: buttonB.w, h: buttonB.h),
]
// Cursor shapes: arrow, I-beam while over the text field, arrow again.
events.cursors = [
    CursorEvent(t: 0, id: "arrow", hotspotX: 6, hotspotY: 6, w: 48, h: 64),
    CursorEvent(t: 2.45, id: "ibeam", hotspotX: 16, hotspotY: 24, w: 32, h: 48),
    CursorEvent(t: 4.5, id: "arrow", hotspotX: 6, hotspotY: 6, w: 48, h: 64),
]
let typedCount: (Double) -> Int = { t in typeTimes.filter { $0 <= t && $0 < 4.0 }.count }

// MARK: - Drawing

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func makeContext(_ w: Int, _ h: Int, data: UnsafeMutableRawPointer? = nil, bytesPerRow: Int = 0) -> CGContext {
    CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: sRGB,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
}

/// Runs AppKit drawing with a top-left origin in source pixels.
func drawFlipped(_ ctx: CGContext, height: Int, _ body: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    let prev = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    body()
    NSGraphicsContext.current = prev
    ctx.restoreGState()
}

func text(_ s: String, _ x: Double, _ y: Double, size: Double, weight: NSFont.Weight = .regular,
          color: NSColor = .black, mono: Bool = false) {
    let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
}

func fill(_ b: Box, _ color: NSColor, radius: Double = 0) {
    color.setFill()
    NSBezierPath(roundedRect: NSRect(x: b.x, y: b.y, width: b.w, height: b.h), xRadius: radius, yRadius: radius).fill()
}

func drawStatic() -> CGImage {
    let ctx = makeContext(W, H)
    drawFlipped(ctx, height: H) {
        NSColor(srgbRed: 0.965, green: 0.965, blue: 0.975, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: W, height: H).fill()
        // Grid: minor every 40 px, major every 200 px.
        for gx in stride(from: 0, through: W, by: 40) {
            (gx % 200 == 0 ? NSColor(white: 0.70, alpha: 1) : NSColor(white: 0.88, alpha: 1)).setFill()
            NSRect(x: Double(gx), y: 0, width: gx % 200 == 0 ? 2 : 1, height: Double(H)).fill()
        }
        for gy in stride(from: 0, through: H, by: 40) {
            (gy % 200 == 0 ? NSColor(white: 0.70, alpha: 1) : NSColor(white: 0.88, alpha: 1)).setFill()
            NSRect(x: 0, y: Double(gy), width: Double(W), height: gy % 200 == 0 ? 2 : 1).fill()
        }
        // Menu-bar-like strip.
        fill(Box(x: 0, y: 0, w: Double(W), h: 48), NSColor(white: 0.93, alpha: 1))
        text("Glide Fixture   File   Edit   View   Window   Help", 28, 8, size: 26, weight: .medium)

        // Text panel at several sizes (2x pixels: 9pt…32pt).
        let panel = Box(x: 1500, y: 120, w: 1240, h: 640)
        fill(panel, .white, radius: 20)
        var y = panel.y + 30
        for size in [18.0, 22.0, 26.0, 32.0, 44.0, 64.0] {
            text("\(Int(size))px The quick brown fox jumps over the lazy dog" + (size < 44 ? " 0123456789" : ""), panel.x + 30, y, size: size)
            y += size * 1.5
        }

        // Fine line patterns: 1px/2px stripes and a checkerboard (aliasing torture test).
        let lines = Box(x: 120, y: 1000, w: 600, h: 400)
        fill(lines, .white)
        NSColor.black.setFill()
        for i in stride(from: 0, to: 200, by: 2) { NSRect(x: lines.x + 20 + Double(i), y: lines.y + 20, width: 1, height: 160).fill() }
        for i in stride(from: 0, to: 200, by: 4) { NSRect(x: lines.x + 260 + Double(i), y: lines.y + 20, width: 2, height: 160).fill() }
        for cy in 0..<40 { for cx in 0..<40 where (cx + cy) % 2 == 0 {
            NSRect(x: lines.x + 20 + Double(cx * 4), y: lines.y + 210 + Double(cy * 4), width: 4, height: 4).fill()
        } }
        text("1px / 2px stripes, 4px checker", lines.x + 220, lines.y + 300, size: 22)

        // Buttons and field.
        for (b, label) in [(buttonA, "Button A"), (buttonB, "Button B"), (buttonC, "Button C")] {
            fill(b, NSColor(srgbRed: 0.20, green: 0.47, blue: 0.96, alpha: 1), radius: 14)
            text(label, b.x + 80, b.y + 22, size: 36, weight: .semibold, color: .white)
            // Crosshair on the exact center: the cursor hotspot must land here at the click.
            NSColor.yellow.setFill()
            NSRect(x: b.cx - 1, y: b.cy - 12, width: 2, height: 24).fill()
            NSRect(x: b.cx - 12, y: b.cy - 1, width: 24, height: 2).fill()
        }
        fill(Box(x: field.x - 2, y: field.y - 2, w: field.w + 4, h: field.h + 4), NSColor(white: 0.6, alpha: 1), radius: 10)
        fill(field, .white, radius: 9)
        text("Text field", field.x, field.y - 40, size: 24, color: .darkGray)
        text("Scroll area near Button B →", 1700, 1530, size: 28, color: .darkGray)
    }
    return ctx.makeImage()!
}

let staticImage = drawStatic()

func drawFrame(into pb: CVPixelBuffer, time: Double) {
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let ctx = makeContext(W, H, data: CVPixelBufferGetBaseAddress(pb), bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
    ctx.draw(staticImage, in: CGRect(x: 0, y: 0, width: W, height: H))
    drawFlipped(ctx, height: H) {
        // Digital clock showing the exact frame time.
        let clock = Box(x: 1700, y: 820, w: 760, h: 150)
        fill(clock, NSColor(white: 0.12, alpha: 1), radius: 16)
        let ms = Int((time * 1000).rounded())
        text(String(format: "t = %02d:%02d.%03d", ms / 60000, (ms / 1000) % 60, ms % 1000), clock.x + 40, clock.y + 30,
             size: 76, weight: .medium, color: .white, mono: true)
        // Analog clock: one revolution per 4 s.
        let c = (x: 2620.0, y: 1180.0), r = 140.0
        NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
        NSColor.black.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)); ring.lineWidth = 4; ring.stroke()
        for k in 0..<12 {
            let a = Double(k) / 12 * 2 * .pi
            let p = NSBezierPath()
            p.move(to: NSPoint(x: c.x + sin(a) * r * 0.82, y: c.y - cos(a) * r * 0.82))
            p.line(to: NSPoint(x: c.x + sin(a) * r * 0.95, y: c.y - cos(a) * r * 0.95))
            p.lineWidth = 3; p.stroke()
        }
        let a = time / 4 * 2 * .pi
        NSColor.red.setStroke()
        let hand = NSBezierPath()
        hand.move(to: NSPoint(x: c.x, y: c.y))
        hand.line(to: NSPoint(x: c.x + sin(a) * r * 0.9, y: c.y - cos(a) * r * 0.9))
        hand.lineWidth = 6; hand.lineCapStyle = .round; hand.stroke()
        // Typed text appears in the field.
        let n = typedCount(time)
        if n > 0 { text(String(typedText.prefix(n)), field.x + 20, field.y + 20, size: 30) }
        // Scroll content moves while scrolling.
        let scrolled = events.scrolls.filter { $0.t <= time }.reduce(0.0) { $0 - $1.dy }
        let list = Box(x: 1700, y: 1200, w: 560, h: 280)
        fill(list, .white, radius: 10)
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: list.x, y: list.y, width: list.w, height: list.h)).addClip()
        for row in 0..<30 {
            let ry = list.y + 10 + Double(row) * 44 - scrolled * 2
            text("Row \(row + 1)  — scrolling content", list.x + 20, ry, size: 26)
        }
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

// MARK: - Cursor sprites

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { throw GlideError.message("PNG encode failed") }
    try data.write(to: url)
}

/// Sprites are drawn at 4× points (2× the 2× source scale) so they stay crisp when enlarged.
func cursorSprite(widthPt: Double, heightPt: Double, _ draw: (NSBezierPath) -> Void) -> CGImage {
    let k = 4.0
    let w = Int(widthPt * k), h = Int(heightPt * k)
    let ctx = makeContext(w, h)
    drawFlipped(ctx, height: h) {
        let xf = NSAffineTransform(); xf.scale(by: k); xf.concat()
        let path = NSBezierPath()
        draw(path)
        let shadow = NSShadow(); shadow.shadowBlurRadius = 1.5; shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowColor = NSColor(white: 0, alpha: 0.45); shadow.set()
        NSColor.white.setStroke(); path.lineWidth = 2.0; path.lineJoinStyle = .round; path.stroke()
        NSShadow().set()
        NSColor.black.setFill(); path.fill()
    }
    return ctx.makeImage()!
}

let arrow = cursorSprite(widthPt: 24, heightPt: 32) { p in
    let o = 3.0
    p.move(to: NSPoint(x: o, y: o))
    p.line(to: NSPoint(x: o, y: o + 16.5))
    p.line(to: NSPoint(x: o + 4, y: o + 12.8))
    p.line(to: NSPoint(x: o + 6.6, y: o + 18.6))
    p.line(to: NSPoint(x: o + 9.2, y: o + 17.5))
    p.line(to: NSPoint(x: o + 6.7, y: o + 11.8))
    p.line(to: NSPoint(x: o + 11.8, y: o + 11.8))
    p.close()
}
let ibeam = cursorSprite(widthPt: 16, heightPt: 24) { p in
    p.appendRect(NSRect(x: 7.25, y: 4, width: 1.5, height: 16))
    p.appendRect(NSRect(x: 4.5, y: 3, width: 7, height: 1.5))
    p.appendRect(NSRect(x: 4.5, y: 19.5, width: 7, height: 1.5))
}

// MARK: - Write project

do {
    try? FileManager.default.removeItem(at: outURL)
    try GlideProject.createDirectories(at: outURL)
    var manifest = Manifest(displayID: 1, displayX: 0, displayY: 0, displayWidth: Double(W) / scaleFactor,
                            displayHeight: Double(H) / scaleFactor, scaleFactor: scaleFactor,
                            videoWidth: W, videoHeight: H, fps: 60, startHostTime: 0, duration: duration)
    if withAudio {
        // System audio: a 60 ms 1 kHz beep at every click (on the recording timeline, starting at 0).
        // Mic: a quiet 440 Hz tone, file starting 0.2 s before the first frame, with a 1 s silence at 5–6 s.
        let clickTimes = events.clicks.filter { $0.phase == "down" }.map(\.t)
        try writeTone(to: outURL.appendingPathComponent("system-audio.caf"), length: duration) { t in
            clickTimes.contains { t >= $0 && t < $0 + 0.06 } ? 0.5 * sin(2 * .pi * 1000 * t) : 0
        }
        try writeTone(to: outURL.appendingPathComponent("mic.caf"), length: duration + 0.2) { t in
            let rt = t - 0.2
            return rt >= 5 && rt < 6 ? 0 : 0.2 * sin(2 * .pi * 440 * t)
        }
        manifest.audio = [MediaTrack(kind: "system", file: "system-audio.caf", startTime: 0, deviceName: "System Audio"),
                          MediaTrack(kind: "mic", file: "mic.caf", startTime: -0.2, deviceName: "Fixture Mic")]
    }
    if withWebcam {
        try writeWebcam(to: outURL.appendingPathComponent("webcam.mov"), length: duration + 0.1)
        manifest.webcam = MediaTrack(kind: "webcam", file: "webcam.mov", startTime: -0.1, deviceName: "Fixture Camera")
    }
    let project = GlideProject(url: outURL, manifest: manifest, events: events)
    try project.save(includeSettings: false)
    try writePNG(arrow, to: project.cursorURL(id: "arrow"))
    try writePNG(ibeam, to: project.cursorURL(id: "ibeam"))

    // Variable-frame-rate timestamps.
    var frameTimes: [Double] = []
    var ft = 0.0
    var frng = LCG(state: 7)
    let steps = [1, 1, 1, 1, 2, 2, 3, 6, 12]
    while ft < duration {
        frameTimes.append(ft)
        ft += Double(steps[Int(frng.next() * Double(steps.count))]) / 60.0
    }

    let writer = try AVAssetWriter(outputURL: project.screenURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: RawVideoFormat.writerSettings(width: W, height: H))
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: RawVideoFormat.bgraBufferAttributes(width: W, height: H))
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? GlideError.message("startWriting failed") }
    let timescale: CMTimeScale = 600
    writer.startSession(atSourceTime: .zero)
    for (i, ftime) in frameTimes.enumerated() {
        guard let pool = adaptor.pixelBufferPool else { throw GlideError.message("no pixel buffer pool") }
        var pbOut: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
        guard let pb = pbOut else { throw GlideError.message("pixel buffer alloc failed") }
        drawFrame(into: pb, time: ftime)
        ColorTags.apply709(pb)
        while !input.isReadyForMoreMediaData { usleep(1000) }
        let pts = CMTime(value: CMTimeValue((ftime * Double(timescale)).rounded()), timescale: timescale)
        guard adaptor.append(pb, withPresentationTime: pts) else { throw writer.error ?? GlideError.message("append failed") }
        if i % 60 == 0 { FileHandle.standardError.write("frame \(i)/\(frameTimes.count) t=\(String(format: "%.2f", ftime))\n".data(using: .utf8)!) }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: timescale))
    let sema = DispatchSemaphore(value: 0)
    writer.finishWriting { sema.signal() }
    sema.wait()
    if writer.status != .completed { throw writer.error ?? GlideError.message("finishWriting failed") }
    print("Wrote \(outURL.path): \(frameTimes.count) frames (VFR), \(duration)s")
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
