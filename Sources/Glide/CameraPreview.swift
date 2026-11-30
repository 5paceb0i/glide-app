import AppKit
import AVFoundation
import GlideCore

/// A live, mirrored picture of the camera in the bottom-right corner of the screen while the
/// recording bar is up, so the user can check how they look. Before recording it runs its own
/// capture session; while recording it shows the recorder's (one session on the camera). It
/// belongs to Glide, so it is never in a recording.
@MainActor
final class CameraPreview {
    private var panel: NSPanel?
    /// The preview's own session (before recording).
    private var session: AVCaptureSession?
    private var deviceID: String?
    private let layer = AVCaptureVideoPreviewLayer()
    /// "Camera is starting…" over the (still black) picture until the camera shows one.
    private let loading = NSStackView()
    private var watcher: FrameWatcher?
    /// Session start/stop block; never on the main thread.
    private let queue = DispatchQueue(label: "glide.camera-preview")

    static let size = NSSize(width: 180, height: 180)
    static let margin: CGFloat = 20

    /// Shows the preview of `deviceID` (nil = the default camera) on `screen`, or hides it.
    /// `recorder`: the recording's webcam session, shown instead of the preview's own; with
    /// `paused` (recording is starting) the camera is left free for the recorder.
    func update(show: Bool, deviceID: String?, recorder: AVCaptureSession?, paused: Bool, screen: NSScreen?) {
        guard show, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let device = deviceID.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .video) else {
            hide()
            return
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let recorder {
            stopOwnSession()
            if layer.session !== recorder { layer.session = recorder }
            setLoading(false) // the recorder waits for a real picture before recording starts
        } else if paused {
            stopOwnSession()
            setLoading(true)
        } else if session == nil || self.deviceID != device.uniqueID {
            startSession(device)
        }
        applyMirror()
        if let vf = (screen ?? NSScreen.main)?.visibleFrame {
            let s = Self.size
            panel.setFrame(NSRect(x: vf.maxX - s.width - Self.margin, y: vf.minY + Self.margin, width: s.width, height: s.height),
                           display: true)
        }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        }
    }

    func hide() {
        panel?.orderOut(nil)
        setLoading(true)
        stopOwnSession()
        layer.session = nil
    }

    private func stopOwnSession() {
        guard let s = session else { return }
        if layer.session === s { layer.session = nil }
        queue.async { s.stopRunning() }
        session = nil
        deviceID = nil
        watcher = nil
    }

    private func setLoading(_ on: Bool) {
        guard loading.isHidden == on else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            loading.animator().isHidden = !on
        }
    }

    private func startSession(_ device: AVCaptureDevice) {
        stopOwnSession()
        let s = AVCaptureSession()
        guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input) else { hide(); return }
        s.beginConfiguration()
        s.sessionPreset = .medium
        s.addInput(input)
        // Watches for the first real (not black) frame to drop the loading text.
        let w = FrameWatcher { [weak self, weak s] in
            DispatchQueue.main.async {
                guard let self, let s, self.session === s else { return }
                self.setLoading(false)
            }
        }
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(w, queue: w.queue)
        if s.canAddOutput(out) { s.addOutput(out) } else { w.ready() }
        s.commitConfiguration()
        watcher = w
        setLoading(true)
        session = s
        deviceID = device.uniqueID
        layer.session = s
        applyMirror()
        queue.async { s.startRunning() }
    }

    /// Always mirrored, like looking in a mirror (the recording itself follows the webcam setting).
    private func applyMirror() {
        guard let c = layer.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = true
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2) // with the recording bar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true

        let view = NSView(frame: NSRect(origin: .zero, size: Self.size))
        view.wantsLayer = true
        view.layer?.cornerRadius = Self.size.width * 0.28 // squircle
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        view.layer?.borderWidth = 1
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.insertSublayer(layer, at: 0)
        view.toolTip = "Camera preview (mirrored). Drag to move it."

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.startAnimation(nil)
        let text = NSTextField(labelWithString: "Camera is starting…")
        text.font = .systemFont(ofSize: 12, weight: .medium)
        text.textColor = NSColor.white.withAlphaComponent(0.8)
        loading.orientation = .vertical
        loading.spacing = 8
        loading.alignment = .centerX
        loading.addArrangedSubview(spinner)
        loading.addArrangedSubview(text)
        loading.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loading)
        NSLayoutConstraint.activate([loading.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                                     loading.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        p.contentView = view
        return p
    }
}

/// Calls `onReady` once, at the camera's first real (not black) frame, or 1 s after its first
/// frame (dark room, covered lens).
private final class FrameWatcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "glide.camera-preview.frames")
    private let onReady: () -> Void
    private var first: Date?
    private var done = false

    init(onReady: @escaping () -> Void) { self.onReady = onReady }

    func ready() {
        guard !done else { return }
        done = true
        onReady()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !done, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        let now = Date()
        if first == nil { first = now }
        if !CaptureDevices.isWarmingUp(pb) || now.timeIntervalSince(first!) > 1 { ready() }
    }
}
