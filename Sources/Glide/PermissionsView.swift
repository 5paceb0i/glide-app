import GlideCore
import SwiftUI

struct PermissionsView: View {
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "record.circle")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [Theme.accent, Theme.zoom],
                                                                                    startPoint: .topLeading, endPoint: .bottomTrailing)))
                .shadow(color: Theme.accent.opacity(0.4), radius: 10, y: 4)
            Text("Welcome to Glide").font(.system(size: 26, weight: .semibold))
            Text("Glide needs two permissions to record. Nothing leaves your Mac; typed text is never stored (only shortcuts like ⌘C, to show them in the video).")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textMuted)

            row(title: "Screen Recording",
                detail: "Captures the display. After granting it, macOS may ask you to quit and reopen Glide.",
                granted: model.screenGranted) {
                Permissions.requestScreenRecording()
                NSWorkspace.shared.open(Permissions.settingsURL(.screenRecording))
            }
            row(title: "Accessibility",
                detail: "Records mouse/keyboard activity (to drive auto-zoom) and finds the clicked UI element.",
                granted: model.accessibilityGranted) {
                Permissions.requestAccessibility()
                NSWorkspace.shared.open(Permissions.settingsURL(.accessibility))
            }

            HStack(spacing: 8) {
                Button { model.refreshPermissions() } label: { Label("Check Again", systemImage: "arrow.clockwise") }
                    .buttonStyle(GlideButtonStyle(kind: .secondary))
                Button { relaunch() } label: { Label("Quit & Reopen Glide", systemImage: "power") }
                    .buttonStyle(GlideButtonStyle(kind: .ghost))
                Spacer()
            }
            if case .failed(let msg) = model.phase {
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.record)
            }
        }
        .padding(40)
        .frame(maxWidth: 640, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(Theme.surface)
        .onReceive(timer) { _ in model.refreshPermissions() }
    }

    private func row(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: granted ? "checkmark" : "lock.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? Color.green : Color.orange)
                .frame(width: 32, height: 32)
                .background(Circle().fill((granted ? Color.green : Color.orange).opacity(0.15)))
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("Granted").font(.system(size: 11.5, weight: .regular)).foregroundStyle(.green)
            } else {
                Button("Grant…", action: action).buttonStyle(GlideButtonStyle(kind: .primary, size: .small))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(granted ? Color.green.opacity(0.35) : Theme.border))
        .animation(.easeOut(duration: 0.25), value: granted)
    }

    private func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}
