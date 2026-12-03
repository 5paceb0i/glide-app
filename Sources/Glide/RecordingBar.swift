import AppKit
import Combine
import GlideCore
import SwiftUI

/// Display or window: how the next recording's source is picked.
enum CaptureMode: String {
    case display, window, area
}

/// The floating bar at the bottom of the screen: Display/Window mode, system audio / mic / camera,
/// close. Recording starts from the overlays the mode shows (every display, or the window under the
/// pointer). While recording the bar turns into a Stop button with the elapsed time. It belongs to
/// Glide, so it is never in the recording.
struct RecordingBar: View {
    @EnvironmentObject var model: AppModel
    @Namespace private var modeNS

    var body: some View {
        VStack(spacing: 8) {
            if case .failed(let msg) = model.phase {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.record)
                    Text(msg).font(.system(size: 12)).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.record.opacity(0.4)))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                switch model.phase {
                case .recording: recordingControls
                case .saving: busy("Saving…")
                case .starting: busy("Starting…")
                default: setupControls
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 18).fill(.ultraThickMaterial))
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        }
        // Transparent room around the bar so its shadow fades out inside the panel instead of
        // being cut off at the panel's edge (radius 12 + offset 4 needs ~30 pt below).
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .padding(.bottom, 32)
        .fixedSize()
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.phase)
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13, weight: .regular)).foregroundStyle(Theme.textMuted)
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var setupControls: some View {
        // Display / Window switch with a sliding highlight.
        HStack(spacing: 2) {
            modeButton(.display, title: "Display", icon: "display")
            modeButton(.window, title: "Window", icon: "macwindow")
            modeButton(.area, title: "Area", icon: "rectangle.dashed")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11).fill(Theme.pressed.opacity(0.7)))
        .help("Record a whole display, one window, or an area of the screen")

        Text(modeHint)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textMuted)
            .fixedSize()
            .id(model.captureMode)
            .transition(.opacity)
        BarDivider()
        RecordingSources()
        BarDivider()
        Button { model.hideRecordingBar() } label: { Image(systemName: "xmark") }
            .buttonStyle(IconButtonStyle(size: 30))
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
    }

    private var modeHint: String {
        switch model.captureMode {
        case .display: return "Click Start Recording on a display"
        case .window: return "Hover a window, then click Start Recording"
        case .area: return "Drag to select an area, then click Start Recording"
        }
    }

    private func modeButton(_ mode: CaptureMode, title: String, icon: String) -> some View {
        ModeButton(title: title, icon: icon, selected: model.captureMode == mode, ns: modeNS) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.setCaptureMode(mode) }
        }
    }

    @ViewBuilder private var recordingControls: some View {
        Button {
            Task { await model.stopRecording() }
        } label: {
            Label("Stop", systemImage: "stop.fill")
        }
        .buttonStyle(GlideButtonStyle(kind: .record))
        .help("Stop recording (⌘⇧2)")
        HStack(spacing: 8) {
            PulsingDot()
            if let start = model.recordingStartedAt {
                TimelineView(.periodic(from: start, by: 1)) { ctx in
                    let s = max(Int(ctx.date.timeIntervalSince(start)), 0)
                    Text(String(format: "%d:%02d", s / 60, s % 60))
                        .font(.system(size: 15, weight: .medium).monospacedDigit())
                        .frame(minWidth: 44, alignment: .leading)
                }
            }
        }
        BarDivider()
        Label(model.recordingLabel, systemImage: model.recordingIcon)
            .labelStyle(TightLabelStyle())
            .font(.system(size: 12))
            .foregroundStyle(Theme.textMuted)
            .lineLimit(1)
            .frame(maxWidth: 220, alignment: .leading)
            .padding(.trailing, 6)
    }
}

private struct ModeButton: View {
    let title: String
    let icon: String
    let selected: Bool
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(TightLabelStyle())
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(selected ? Color.white : hovering ? Color.primary : Theme.textMuted)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8).fill(Theme.accent)
                            .shadow(color: Theme.accent.opacity(0.4), radius: 4, y: 1)
                            .matchedGeometryEffect(id: "mode", in: ns)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 8).fill(Theme.hover)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
    }
}

private struct BarDivider: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 26)
    }
}

/// Red recording dot that gently pulses.
private struct PulsingDot: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().fill(Theme.record.opacity(0.35)).frame(width: 16, height: 16).scaleEffect(pulse ? 1.15 : 0.6)
                .opacity(pulse ? 0 : 1)
            Circle().fill(Theme.record).frame(width: 9, height: 9)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

// MARK: - Bar panel

/// Borderless floating panel that can take key focus (for Esc).
private final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Window levels: target overlays above normal windows, the bar above the overlays.
private extension NSWindow.Level {
    static let glideOverlay = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    static let glideBar = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
}

/// Global top-left points (CG) → Cocoa screen coordinates (bottom-left of the primary screen).
private func cocoaRect(_ r: CGRect) -> NSRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}

/// Shows/hides the recording bar (kept centered horizontally as its content changes size) and the
/// target overlays of the current mode.
@MainActor
final class RecordingBarController {
    private var panel: BarPanel?
    /// Bottom-centre point the bar is pinned to (Cocoa screen coordinates). Set at the bottom of the
    /// screen when shown, and by the user dragging the bar. Content size changes keep this point.
    private var anchor: NSPoint?
    private let overlays = TargetOverlays()
    private let camera = CameraPreview()

    var isVisible: Bool { panel?.isVisible ?? false }

    /// `activate: false` shows it without taking focus (e.g. the Stop control after ⌘R).
    func show(model: AppModel, activate: Bool = true) {
        let panel = self.panel ?? makePanel(model: model)
        self.panel = panel
        if !panel.isVisible {
            positionAtBottom(panel)
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        // SwiftUI sizes the content after the first layout pass; place it again once that happened.
        DispatchQueue.main.async { [weak self] in self?.applyAnchor() }
        updateOverlays(model: model)
    }

    func hide() {
        overlays.hideAll()
        overlays.area.hideRecordingFrame()
        camera.hide()
        panel?.orderOut(nil)
    }

    /// The camera preview: while the bar is up with the camera on, before and during recording.
    func updateCameraPreview(model: AppModel) {
        let recorder = model.isRecording ? model.webcamSession : nil
        camera.update(show: isVisible && model.phase != .saving && model.recordingOptions.camera
                          && (!model.isRecording || recorder != nil),
                      deviceID: model.recordingOptions.cameraID, recorder: recorder,
                      paused: model.phase == .starting, screen: panel?.screen)
    }

    /// Overlays are shown only while the bar is up and nothing is being recorded. While an area
    /// is recorded, an outline marks it.
    func updateOverlays(model: AppModel) {
        if model.isRecording, case .area(let a) = model.recordingOptions.target {
            overlays.area.showRecordingFrame(a)
        } else {
            overlays.area.hideRecordingFrame()
        }
        updateCameraPreview(model: model)
        guard isVisible, !model.isBusy else { overlays.hideAll(); return }
        overlays.show(mode: model.captureMode, onStart: { [weak model] target, label in
            Task { await model?.startRecording(target: target, label: label) }
        }, onCancel: { [weak model] in model?.hideRecordingBar() })
    }

    private func makePanel(model: AppModel) -> BarPanel {
        let host = NSHostingController(rootView: RecordingBar().environmentObject(model))
        host.sizingOptions = [.preferredContentSize]
        let panel = BarPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 80),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the SwiftUI content draws its own rounded material
        panel.level = .glideBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Only a drag by the user moves the anchor (resizes also post didMove).
                guard let self, let panel = self.panel, NSEvent.pressedMouseButtons & 1 != 0 else { return }
                self.anchor = NSPoint(x: panel.frame.midX, y: panel.frame.minY)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAnchor() }
        }
        return panel
    }

    private func positionAtBottom(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        panel.layoutIfNeeded()
        anchor = NSPoint(x: vf.midX, y: vf.minY + 4) // bar sits ~36 pt above the Dock (panel has 32 pt of shadow room)
        applyAnchor()
    }

    /// Puts the bar's bottom-centre on the anchor, then keeps the whole bar inside the visible frame
    /// of the screen it is on.
    private func applyAnchor() {
        guard let panel, let anchor else { return }
        let size = panel.frame.size
        var origin = NSPoint(x: (anchor.x - size.width / 2).rounded(), y: anchor.y.rounded())
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        if let vf = screen?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX), max(vf.maxX - size.width, vf.minX))
            origin.y = min(max(origin.y, vf.minY), max(vf.maxY - size.height, vf.minY))
        }
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }
}

// MARK: - Target overlays

/// The translucent green overlays to start a recording from: one per display in Display mode, or
/// one over the window under the pointer in Window mode.
@MainActor
private final class TargetOverlays {
    typealias Start = (CaptureTarget, String) -> Void

    private var displayPanels: [OverlayPanel] = []
    private var windowPanel: OverlayPanel?
    private var hoverTimer: Timer?
    private var hovered: HoveredWindow?
    private var mode: CaptureMode?
    private var onStart: Start?
    let area = AreaOverlays()

    func show(mode: CaptureMode, onStart: @escaping Start, onCancel: @escaping () -> Void) {
        self.onStart = onStart
        let shown: Bool
        switch mode {
        case .display: shown = !displayPanels.isEmpty
        case .window: shown = hoverTimer != nil
        case .area: shown = area.isShown
        }
        if self.mode == mode, shown { return }
        hideAll()
        self.mode = mode
        switch mode {
        case .display: showDisplays()
        case .window: startHovering()
        case .area: area.show(onStart: { [weak self] t, l in self?.start(t, l) }, onCancel: onCancel)
        }
    }

    func hideAll() {
        area.hide()
        displayPanels.forEach { $0.orderOut(nil) }
        displayPanels = []
        hoverTimer?.invalidate()
        hoverTimer = nil
        windowPanel?.orderOut(nil)
        hovered = nil
        mode = nil
    }

    private func start(_ target: CaptureTarget, _ label: String) {
        let f = onStart
        hideAll()
        f?(target, label)
    }

    private func showDisplays() {
        let names = CaptureChoices.displayNames()
        for screen in NSScreen.screens {
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = n.uint32Value
            let name = names[id] ?? "Display"
            let px = CGDisplayCopyDisplayMode(id).map { "\($0.pixelWidth) × \($0.pixelHeight)" } ?? ""
            let panel = OverlayPanel()
            panel.state.title = name
            panel.state.detail = px.isEmpty ? "" : px + " px"
            panel.state.icon = Image(systemName: "display")
            panel.state.onStart = { [weak self] in self?.start(.display(id), name) }
            panel.present(at: screen.frame)
            displayPanels.append(panel)
        }
    }

    private func startHovering() {
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        RunLoop.main.add(t, forMode: .common)
        hoverTimer = t
        updateHover()
    }

    private func updateHover() {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        // Over the bar (or another Glide window): keep the current overlay.
        if Self.ownWindowContains(mouse) { return }
        let found = HoveredWindow.under(mouse)
        if found == hovered { return }
        hovered = found
        guard let w = found else { windowPanel?.orderOut(nil); return }
        let panel = windowPanel ?? OverlayPanel()
        windowPanel = panel
        let label = w.title.isEmpty ? w.appName : "\(w.appName) — \(w.title)"
        panel.state.title = w.appName
        panel.state.subtitle = w.title
        // The recorded size in pixels (window titles may contain their own numbers, e.g. Terminal's
        // "173×40" columns × rows).
        let scale = NSScreen.screens.first { NSMouseInRect(NSPoint(x: cocoaRect(w.frame).midX, y: cocoaRect(w.frame).midY), $0.frame, false) }?
            .backingScaleFactor ?? 1
        panel.state.detail = "\(Int((w.frame.width * scale).rounded())) × \(Int((w.frame.height * scale).rounded())) px"
        panel.state.icon = NSRunningApplication(processIdentifier: w.pid)?.icon.map { Image(nsImage: $0) } ?? Image(systemName: "macwindow")
        panel.state.onStart = { [weak self] in self?.start(.window(w.id), label) }
        // Clicking the overlay outside the button brings that app forward.
        panel.state.onBackground = { NSRunningApplication(processIdentifier: w.pid)?.activate() }
        panel.present(at: cocoaRect(w.frame))
    }

    /// True if one of Glide's own visible windows (the bar, an overlay we keep) is under `p`, except
    /// the window overlay itself, which must not block finding the window beneath it.
    private static func ownWindowContains(_ p: CGPoint) -> Bool {
        let cocoa = NSPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
        return NSApp.windows.contains { w in
            w.isVisible && !(w is OverlayPanel) && w.level == .glideBar && NSMouseInRect(cocoa, w.frame, false)
        }
    }
}

/// The topmost normal window of another app under a point.
private struct HoveredWindow: Equatable {
    var id: UInt32
    var pid: pid_t
    var appName: String
    var title: String
    var frame: CGRect

    static let hiddenOwners: Set<String> = ["Dock", "Window Server", "WindowManager", "Control Centre", "Control Center",
                                            "Notification Centre", "Notification Center", "Spotlight", "SystemUIServer"]

    static func under(_ p: CGPoint) -> HoveredWindow? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list { // front to back
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary), rect.contains(p) else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if hiddenOwners.contains(owner) { continue }
            guard rect.width >= 120, rect.height >= 80, let id = w[kCGWindowNumber as String] as? UInt32 else { return nil }
            let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? owner
            return HoveredWindow(id: id, pid: pid, appName: app, title: w[kCGWindowName as String] as? String ?? "", frame: rect)
        }
        return nil
    }
}

private final class OverlayState: ObservableObject {
    @Published var title = ""
    @Published var subtitle = ""
    /// Recorded size, e.g. "1221 × 595 px".
    @Published var detail = ""
    @Published var icon = Image(systemName: "display")
    var onStart: () -> Void = {}
    var onBackground: () -> Void = {}
}

private struct OverlayView: View {
    @ObservedObject var state: OverlayState

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.green.opacity(0.22))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.green.opacity(0.9), lineWidth: 3))
                .contentShape(Rectangle())
                .onTapGesture { state.onBackground() }
            VStack(spacing: 10) {
                state.icon
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .foregroundStyle(.white)
                Text(state.title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !state.subtitle.isEmpty {
                    Text(state.subtitle)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !state.detail.isEmpty {
                    Text(state.detail)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(.white.opacity(0.15), in: Capsule())
                }
                Button(action: state.onStart) {
                    Label("Start Recording", systemImage: "record.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(SolidRedButtonStyle())
                .padding(.top, 4)
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            .frame(maxWidth: 420)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
            .padding(20)
        }
    }
}

/// Always solid red: the overlay panel never becomes key, and standard button styles draw
/// themselves faded in inactive windows. Lifts on hover, presses in.
struct SolidRedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SolidRedBody(configuration: configuration)
    }
}

private struct SolidRedBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(Theme.record)
                .brightness(configuration.isPressed ? -0.12 : hovering ? 0.06 : 0))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.18)))
            .shadow(color: Theme.record.opacity(hovering ? 0.6 : 0.35), radius: hovering ? 14 : 6, y: 3)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .hoverState($hovering)
            .animation(Theme.pressAnimation, value: configuration.isPressed)
            // Cursor rects and pointerStyle only apply in the active app's key window; this
            // overlay is never key and Glide is usually inactive, so set the cursor directly on
            // every move (hover tracking still runs in inactive windows).
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.pointingHand.set()
                case .ended: NSCursor.arrow.set()
                }
            }
    }
}

/// Accepts the first click, so Start Recording works without first activating Glide.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class OverlayPanel: NSPanel {
    let state = OverlayState()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .glideOverlay
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        let host = FirstMouseHostingView(rootView: OverlayView(state: state))
        // The overlay must match the target exactly; by default a hosting view resizes its window
        // to the SwiftUI content's size (here: the label card).
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Fades in when it appears; glides to the new frame when it moves to another window.
    func present(at rect: NSRect) {
        if isVisible && alphaValue > 0.5 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(rect, display: true)
            }
        } else {
            setFrame(rect, display: true)
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                animator().alphaValue = 1
            }
        }
    }
}

/// Hands the hosting NSWindow to `onWindow` once the view is in it.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = AccessorView()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}
