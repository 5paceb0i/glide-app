import GlideCore
import SwiftUI

struct PermissionsView: View {
    @EnvironmentObject var model: AppModel
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Welcome to Glide").font(.largeTitle.bold())
            Text("Glide needs two permissions to record. Nothing leaves your Mac; typed characters are never stored.")
                .foregroundStyle(.secondary)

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

            HStack {
                Button("Check Again") { model.refreshPermissions() }
                Button("Quit & Reopen Glide") { relaunch() }
                Spacer()
            }
            if case .failed(let msg) = model.phase {
                Text(msg).foregroundStyle(.red)
            }
        }
        .padding(40)
        .frame(maxWidth: 640, maxHeight: .infinity)
        .onReceive(timer) { _ in model.refreshPermissions() }
    }

    private func row(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.title2)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !granted { Button("Grant…", action: action) }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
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
