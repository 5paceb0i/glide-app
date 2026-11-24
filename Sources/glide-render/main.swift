import AVFoundation
import Foundation
import GlideCore

let usage = """
usage: glide-render <project.glide> --out out.mp4 [options]
       glide-render <project.glide> --stills t1,t2,... --out-dir dir [options]

options:
  --settings s.json     render settings (missing keys use defaults; default: <project>/settings.json)
  --preset NAME         1080p | 1440p | 4k | vertical
  --codec h264|hevc
  --no-blur             disable motion blur
  --set key=value       override any RenderSettings key (repeatable), e.g. --set maxZoom=2.5
  --trim START,END      override the trim range (recording seconds)
  --speed X             clip playback speed (e.g. 1.5, 2, 3)
  --plan                print the zoom segments in effect and exit
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let projectPath = args.first, !projectPath.hasPrefix("-") else { fail(usage) }
args.removeFirst()

func value(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

do {
    var project = try GlideProject.load(from: URL(fileURLWithPath: projectPath))
    var settings = project.settings
    if let path = value("--settings") {
        settings = try RenderSettings.decode(from: Data(contentsOf: URL(fileURLWithPath: path)))
    }
    // Generic overrides go through JSON so any key works.
    var overrides: [String: Any] = [:]
    for (i, a) in args.enumerated() where a == "--set" && i + 1 < args.count {
        let kv = args[i + 1].split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { fail("bad --set \(args[i + 1])") }
        if let d = Double(kv[1]) { overrides[kv[0]] = d }
        else if kv[1] == "true" || kv[1] == "false" { overrides[kv[0]] = kv[1] == "true" }
        else { overrides[kv[0]] = kv[1] }
    }
    switch value("--preset") {
    case "1440p"?: overrides["outputWidth"] = 2560; overrides["outputHeight"] = 1440
    case "4k"?: overrides["outputWidth"] = 3840; overrides["outputHeight"] = 2160
    case "vertical"?: overrides["outputWidth"] = 1080; overrides["outputHeight"] = 1920
    case "1080p"?, nil: break
    case let p?: fail("unknown preset \(p)")
    }
    if let c = value("--codec") { overrides["codec"] = c }
    if args.contains("--no-blur") { overrides["motionBlur"] = false }
    if !overrides.isEmpty {
        var base = try JSONSerialization.jsonObject(with: settings.encoded()) as! [String: Any]
        base.merge(overrides) { _, n in n }
        settings = try RenderSettings.decode(from: JSONSerialization.data(withJSONObject: base))
    }
    project.settings = settings
    if let tr = value("--trim") {
        let p = tr.split(separator: ",").compactMap { Double($0) }
        guard p.count == 2 else { fail("bad --trim \(tr)") }
        project.edits.trimStart = p[0]; project.edits.trimEnd = p[1]
    }

    if let sp = value("--speed") {
        guard let v = Double(sp), v > 0 else { fail("bad --speed \(sp)") }
        project.edits.speed = v
    }

    if args.contains("--plan") {
        print(project.edits.zooms == nil ? "automatic zooms:" : "edited zooms:")
        for s in project.plan(settings: settings).segments {
            print(String(format: "segment %.2f–%.2f (events %.2f–%.2f) center (%.0f, %.0f) scale %.2f",
                         s.start, s.end, s.firstEvent, s.lastEvent, s.centerX, s.centerY, s.scale))
        }
        exit(0)
    }

    if let stills = value("--preview-stills") {
        // Same as --stills but through the live-preview path (AVPlayer source + seeking).
        let times = stills.split(separator: ",").compactMap { Double($0) }
        let outDir = URL(fileURLWithPath: value("--out-dir") ?? ".")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let source = PlayerFrameSource(url: project.screenURL)
        let cam = project.manifest.webcam.map { StreamingFrameSource(url: project.fileURL($0)) }
        let camStart = project.manifest.webcam?.startTime ?? 0
        let renderer = try await Renderer(project: project, settings: settings, source: source, webcamSource: cam)
        let pb = try PixelBufferImage.makeBGRA(width: settings.outputWidth, height: settings.outputHeight)
        for t in times {
            await withCheckedContinuation { c in source.seek(to: t) { c.resume() } }
            _ = cam?.frame(at: t - camStart) // start decoding there
            var waited = 0
            while (!source.hasNewFrame(at: t) || !(cam?.isReady(at: t - camStart) ?? true)) && waited < 300 {
                try await Task.sleep(nanoseconds: 10_000_000); waited += 1
            }
            let stats = try renderer.render(time: t, into: pb)
            let url = outDir.appendingPathComponent(String(format: "preview_%06.3f.png", t))
            guard let img = PixelBufferImage.cgImage(from: pb) else { fail("readback failed") }
            try PixelBufferImage.writePNG(img, to: url)
            print(String(format: "%@  t=%.3f waited=%dms blurSamples=%d", url.lastPathComponent, t, waited * 10, stats.samples))
        }
        exit(0)
    }

    if let stills = value("--stills") {
        let times = stills.split(separator: ",").compactMap { Double($0) }.sorted()
        let outDir = URL(fileURLWithPath: value("--out-dir") ?? ".")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let renderer = try await Renderer(project: project, settings: settings)
        let pb = try PixelBufferImage.makeBGRA(width: settings.outputWidth, height: settings.outputHeight)
        var next = 0
        // Render every frame up to each still so the sequential source decode stays in step.
        for t in times {
            let target = Int(((t - renderer.outputRange.start) / renderer.speed * settings.fps).rounded())
            guard target >= 0, target < renderer.frameCount else { print("skip t=\(t): outside the trimmed range"); continue }
            var stats = FrameStats(samples: 0)
            while next <= target { stats = try renderer.renderFrame(index: next, into: pb); next += 1 }
            let cam = renderer.plan.camera(at: t)
            let url = outDir.appendingPathComponent(String(format: "still_%06.3f.png", t))
            guard let img = PixelBufferImage.cgImage(from: pb) else { fail("readback failed") }
            try PixelBufferImage.writePNG(img, to: url)
            print(String(format: "%@  t=%.3f scale=%.3f center=(%.0f,%.0f) blurSamples=%d",
                         url.lastPathComponent, t, cam.scale, cam.centerX, cam.centerY, stats.samples))
        }
        exit(0)
    }

    guard let out = value("--out") else { fail(usage) }
    var lastPct = -1
    let stats = try await Exporter.export(project: project, settings: settings, to: URL(fileURLWithPath: out)) { p in
        let pct = Int(p * 100)
        if pct / 10 != lastPct / 10 {
            lastPct = pct
            FileHandle.standardError.write("\rrendering… \(pct)%".data(using: .utf8)!)
        }
    }
    FileHandle.standardError.write("\n".data(using: .utf8)!)
    print(String(format: "Wrote %@: %d frames, %.3fs, %dx%d@%.0f, rendered in %.2fs (%.1f× real time), avg blur samples %.2f (gpu wait %.2fs, encoder wait %.2fs)",
                 out, stats.frames, stats.duration, settings.outputWidth, settings.outputHeight, settings.fps,
                 stats.wallSeconds, stats.realtimeFactor, stats.averageSamples, stats.gpuWait, stats.encoderWait))
} catch {
    fail("error: \(error)")
}
