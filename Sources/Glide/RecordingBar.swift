import AppKit
import GlideCore
import SwiftUI

/// The floating bar at the bottom of the screen for starting a recording: what to record (a display
/// or a window), system audio / mic / camera, and Record. While recording it turns into a Stop button
/// with the elapsed time. It belongs to Glide, so it is never in the recording.
struct RecordingBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            if case .failed(let msg) = model.phase {
                Text(msg)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(spacing: 10) {
                switch model.phase {
                case .recording: recordingControls
                case .saving:
                    ProgressView().controlSize(.small)
                    Text("Saving…").foregroundStyle(.secondary)
                case .starting:
                    ProgressView().controlSize(.small)
                    Text("Starting…").foregroundStyle(.secondary)
                default: setupControls
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12)))
        }
        .padding(12) // room for the shadow
        .fixedSize()
    }

    @ViewBuilder private var setupControls: some View {
        SourcePicker()
        Divider().frame(height: 22)
        RecordingSources()
            .controlSize(.large)
        Divider().frame(height: 22)
        Button {
            Task { await model.startRecording() }
        } label: {
            Label("Record", systemImage: "record.circle").frame(minWidth: 70)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .keyboardShortcut(.defaultAction)
        .help("Start recording (Return)")
        Button { model.hideRecordingBar() } label: {
            Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(.cancelAction)
        .help("Close (Esc)")
    }

    @ViewBuilder private var recordingControls: some View {
        Button {
            Task { await model.stopRecording() }
        } label: {
            Label("Stop", systemImage: "stop.fill").frame(minWidth: 60)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .help("Stop recording (⌘⇧2)")
        if let start = model.recordingStartedAt {
            TimelineView(.periodic(from: start, by: 1)) { ctx in
                let s = max(Int(ctx.date.timeIntervalSince(start)), 0)
                Text(String(format: "%d:%02d", s / 60, s % 60))
                    .monospacedDigit()
                    .font(.system(size: 15, weight: .medium))
                    .frame(minWidth: 44, alignment: .leading)
            }
        }
        Label(model.targetName, systemImage: model.targetIsWindow ? "macwindow" : "display")
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: 220, alignment: .leading)
    }
}

/// Dropdown of the displays and windows that can be recorded.
private struct SourcePicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let selection = Binding<CaptureTarget>(get: { model.effectiveTarget }, set: { model.chooseTarget($0) })
        Menu {
            Picker("Displays", selection: selection) {
                ForEach(model.captureChoices.displays) { d in
                    Label("\(d.name)  (\(Int(d.frame.width))×\(Int(d.frame.height)))", systemImage: "display")
                        .tag(CaptureTarget.display(d.id))
                }
            }
            .pickerStyle(.inline)
            if model.captureChoices.windows.isEmpty {
                Text("No windows to record")
            } else {
                Picker("Windows", selection: selection) {
                    ForEach(model.captureChoices.windows) { w in
                        Label { Text(Self.title(w)) } icon: { Image(nsImage: model.appIcon(pid: w.pid)) }
                            .tag(CaptureTarget.window(w.id))
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(model.targetName, systemImage: model.targetIsWindow ? "macwindow" : "display")
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .leading)
        }
        .menuStyle(.button)
        .controlSize(.large)
        .fixedSize()
        .help("Choose a display or window to record")
        .disabled(model.isBusy)
    }

    static func title(_ w: CaptureChoices.Window) -> String {
        let t = w.title.trimmingCharacters(in: .whitespaces)
        let s = t.isEmpty ? w.appName : "\(w.appName) — \(t)"
        return s.count > 70 ? String(s.prefix(69)) + "…" : s
    }
}

// MARK: - Panel

/// Borderless floating panel that can take key focus (for Return / Esc).
private final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows/hides the recording bar and keeps it centered horizontally as its content changes size.
@MainActor
final class RecordingBarController {
    private var panel: BarPanel?
    private var anchorMidX: CGFloat?
    private var refreshTask: Task<Void, Never>?
    private let highlight = TargetHighlight()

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
        refreshTask?.cancel()
        refreshTask = Task { [weak model] in
            // Keep the window list current while the bar is open.
            while !Task.isCancelled {
                await model?.refreshCaptureChoices()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func hide() {
        refreshTask?.cancel()
        refreshTask = nil
        panel?.orderOut(nil)
    }

    /// Briefly outlines a display or window (global points, top-left origin) to show what was chosen.
    func flash(_ rect: CGRect) { highlight.flash(rect) }

    private func makePanel(model: AppModel) -> BarPanel {
        let host = NSHostingController(rootView: RecordingBar().environmentObject(model))
        host.sizingOptions = [.preferredContentSize]
        let panel = BarPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 80),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the SwiftUI content draws its own rounded material
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.anchorMidX = self?.panel?.frame.midX }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, let mid = self.anchorMidX else { return }
                let x = (mid - panel.frame.width / 2).rounded()
                if abs(x - panel.frame.minX) > 0.5 { panel.setFrameOrigin(NSPoint(x: x, y: panel.frame.minY)) }
            }
        }
        return panel
    }

    private func positionAtBottom(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        panel.layoutIfNeeded()
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (vf.midX - size.width / 2).rounded(), y: vf.minY + 20))
        anchorMidX = vf.midX
    }
}

/// A short-lived outline drawn over the chosen display or window.
@MainActor
private final class TargetHighlight {
    private var window: NSWindow?
    private var hideWork: DispatchWorkItem?

    func flash(_ globalRect: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        // Global top-left points → Cocoa (bottom-left of the primary screen).
        let r = NSRect(x: globalRect.minX, y: primary.frame.height - globalRect.maxY,
                       width: globalRect.width, height: globalRect.height)
        let w = window ?? {
            let w = NSWindow(contentRect: r, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.ignoresMouseEvents = true
            w.level = .statusBar
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView:
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 5)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.12))))
            return w
        }()
        window = w
        w.setFrame(r, display: true)
        w.alphaValue = 1
        w.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak w] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                w?.animator().alphaValue = 0
            }, completionHandler: { w?.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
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
