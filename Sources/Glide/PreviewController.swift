import AVFoundation
import GlideCore
import MetalKit
import SwiftUI

/// Live preview: the export renderer drawing into an MTKView, clocked by an AVPlayer.
@MainActor
final class PreviewController: NSObject, ObservableObject {
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    /// The player has actually started (play() seeks first, then starts it).
    private var playerRunning = false
    @Published private(set) var isLoaded = false
    @Published private(set) var loadError: String?
    /// Bumped whenever settings/edits change, so views depending on `range` refresh.
    @Published private(set) var revision = 0

    let device = MTLCreateSystemDefaultDevice()
    private(set) var renderer: Renderer?
    private var source: PlayerFrameSource?
    /// Webcam frames, decoded on demand at whatever time the renderer asks for (follows `source`).
    private var webcam: StreamingFrameSource?
    private weak var view: MTKView?
    private var drawUntil = Date.distantPast
    private var loadID = UUID()
    /// Composition track IDs of the audio tracks, for live volume changes.
    private var audioTrackIDs: [String: CMPersistentTrackID] = [:]
    /// Levelling gains of the audio tracks, by kind.
    private var audioGains: [String: Double] = [:]
    private var edits = ProjectEdits()

    var duration: Double { renderer?.project.manifest.duration ?? 0 }
    var range: (start: Double, end: Double) { renderer?.outputRange ?? (0, 0) }
    /// Clip playback speed: the player runs at this rate.
    var speed: Double { renderer?.speed ?? 1 }
    /// Output (exported video) time of `currentTime`, and the output length.
    var outputTime: Double { (currentTime - range.start) / speed }
    var outputDuration: Double { (range.end - range.start) / speed }

    /// Loads `project`; the playhead starts at `time` (recording seconds) or the trim start.
    func load(project: GlideProject, settings: RenderSettings, at time: Double? = nil) {
        pause()
        let id = UUID()
        loadID = id
        isLoaded = false
        loadError = nil
        renderer = nil
        audioGains = ProjectAudio.gains(project.manifest)
        edits = project.edits
        Task {
            do {
                // With audio: a composition of the screen video and the audio tracks (item time = recording time).
                let audio = try? await ProjectAudio.previewAsset(project: project)
                guard self.loadID == id else { return }
                let source: PlayerFrameSource
                if let audio {
                    let item = AVPlayerItem(asset: audio.asset)
                    item.audioTimePitchAlgorithm = .spectral
                    item.audioMix = ProjectAudio.audioMix(edits: self.edits, gains: self.audioGains, trackIDs: audio.trackIDs)
                    source = PlayerFrameSource(item: item, muted: false)
                    self.audioTrackIDs = audio.trackIDs
                } else {
                    source = PlayerFrameSource(url: project.screenURL)
                    self.audioTrackIDs = [:]
                }
                var webcam: StreamingFrameSource?
                if let cam = project.manifest.webcam, FileManager.default.fileExists(atPath: project.fileURL(cam).path) {
                    let s = StreamingFrameSource(url: project.fileURL(cam))
                    // While paused (after a seek), redraw once the webcam frame is decoded.
                    s.onFrameDecoded = { [weak self] in
                        DispatchQueue.main.async { if let self, !self.isPlaying { self.requestDraw(for: 0.1) } }
                    }
                    webcam = s
                }
                let r = try await Renderer(project: project, settings: settings, source: source, webcamSource: webcam, device: device)
                guard self.loadID == id else { return }
                self.source = source
                self.webcam = webcam
                self.renderer = r
                self.isLoaded = true
                self.seek(to: time ?? r.outputRange.start)
            } catch {
                guard self.loadID == id else { return }
                self.loadError = "\(error)"
            }
        }
    }

    func unload() {
        pause()
        loadID = UUID()
        renderer = nil
        source = nil
        webcam = nil
        isLoaded = false
        requestDraw()
    }

    func update(settings: RenderSettings? = nil, edits: ProjectEdits? = nil) {
        guard let renderer else { return }
        renderer.update(settings: settings, edits: edits)
        revision += 1
        if isPlaying, let source, source.player.rate != Float(speed) { source.player.rate = Float(speed) }
        if let edits {
            self.edits = edits
            applyAudioMix()
        }
        // Keep the playhead inside the (possibly new) trim range.
        let r = renderer.outputRange
        if currentTime < r.start || currentTime > r.end { seek(to: min(max(currentTime, r.start), r.end)) }
        requestDraw()
    }

    /// New levelling gains (measured after the project opened).
    func setAudioGains(_ gains: [String: Double]) {
        audioGains = gains
        applyAudioMix()
    }

    private func applyAudioMix() {
        guard !audioTrackIDs.isEmpty else { return }
        source?.player.currentItem?.audioMix = ProjectAudio.audioMix(edits: edits, gains: audioGains, trackIDs: audioTrackIDs)
    }

    /// Shows the captions of `transcript` (nil = none).
    func setTranscript(_ transcript: Transcript?) {
        renderer?.setTranscript(transcript)
        revision += 1
        requestDraw()
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let source, let renderer else { return }
        let r = renderer.outputRange
        let start = currentTime >= r.end - 1.0 / 60 ? r.start : currentTime
        source.seek(to: start) { [weak self] in
            guard let self, self.source === source, self.isPlaying else { return }
            source.player.playImmediately(atRate: Float(self.speed))
            self.playerRunning = true
        }
        currentTime = start
        isPlaying = true
        requestDraw()
    }

    func pause() {
        playerRunning = false
        source?.player.pause()
        if isPlaying, let source { currentTime = source.player.currentTime().seconds }
        isPlaying = false
        requestDraw()
    }

    func seek(to t: Double) {
        guard let source, let renderer else { return }
        let r = renderer.outputRange
        let clamped = min(max(t, r.start), r.end)
        if isPlaying { source.player.pause(); isPlaying = false }
        playerRunning = false
        currentTime = clamped
        source.seek(to: clamped) { [weak self] in self?.requestDraw() }
        requestDraw()
    }

    /// Jumps by `seconds` of output time, carrying on playing if it was.
    func skip(by seconds: Double) {
        let wasPlaying = isPlaying
        seek(to: currentTime + seconds * speed)
        if wasPlaying, currentTime < range.end - 1.0 / 60 { play() }
    }

    func step(frames: Int) {
        seek(to: currentTime + Double(frames) * speed / 60.0)
    }

    // MARK: Drawing

    /// Keeps the view drawing for a short while (decoded frames can arrive after a seek completes).
    func requestDraw(for seconds: Double = 0.75) {
        drawUntil = max(drawUntil, Date().addingTimeInterval(seconds))
        view?.isPaused = false
    }

    func attach(_ view: MTKView) {
        self.view = view
        view.delegate = self
        requestDraw()
    }

    fileprivate func drawFrame(in view: MTKView) {
        guard let renderer, let drawable = view.currentDrawable,
              let cb = renderer.queue.makeCommandBuffer() else {
            if !isPlaying && Date() > drawUntil { view.isPaused = true }
            return
        }
        var t = currentTime
        if isPlaying, let source {
            t = source.player.currentTime().seconds
            let end = renderer.outputRange.end
            // The player can stop a frame short of the end (the last frame starts before the
            // asset's duration), so also stop once it has stopped on its own near the end.
            let stoppedAtEnd = playerRunning && source.player.rate == 0 && end - t < 0.25
            if t >= end - 0.5 / 60 || stoppedAtEnd {
                t = end
                source.player.pause()
                playerRunning = false
                isPlaying = false
            }
            currentTime = t
        }
        do {
            try renderer.encode(time: t, into: drawable.texture, commandBuffer: cb)
            cb.present(drawable)
        } catch {
            NSLog("Glide preview: \(error)")
        }
        cb.commit()
        if !isPlaying && Date() > drawUntil { view.isPaused = true }
    }
}

extension PreviewController: MTKViewDelegate {
    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        MainActor.assumeIsolated { requestDraw() }
    }

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { drawFrame(in: view) }
    }
}

/// The MTKView hosting the preview. Sized by SwiftUI to the output aspect ratio.
struct PreviewView: NSViewRepresentable {
    let controller: PreviewController

    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: controller.device)
        v.colorPixelFormat = Renderer.pixelFormat
        v.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.enableSetNeedsDisplay = false
        v.isPaused = true
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        controller.attach(v)
        return v
    }

    func updateNSView(_ v: MTKView, context: Context) {}
}
