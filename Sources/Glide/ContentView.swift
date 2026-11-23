import AVKit
import GlideCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.permissionsGranted {
                HSplitView {
                    MainPane()
                        .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                    SettingsPanel()
                        .frame(minWidth: 300, idealWidth: 320, maxWidth: 380)
                }
            } else {
                PermissionsView()
            }
        }
        .onAppear { model.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
    }
}

private struct MainPane: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(12)
            Divider()
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let url = model.outputURL {
                    PlayerView(url: url, version: model.outputVersion)
                } else {
                    placeholder
                }
                if case .rendering(let p) = model.phase {
                    VStack(spacing: 10) {
                        ProgressView(value: p).frame(width: 260)
                        Text("Rendering… \(Int(p * 100))%").font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            Divider()
            statusBar
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                Task { await model.toggleRecording() }
            } label: {
                Label(model.isRecording ? "Stop" : "Record",
                      systemImage: model.isRecording ? "stop.circle.fill" : "record.circle")
                    .frame(minWidth: 80)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(model.isRecording ? .gray : .red)
            .disabled(model.phase == .starting || model.phase == .saving)

            Button("Open Project…") { model.openProject() }
                .disabled(model.isBusy)

            Spacer()

            if model.outputURL != nil || model.project != nil {
                Button { model.revealOutput() } label: { Label("Show in Finder", systemImage: "folder") }
            }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.dashed.badge.record")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Press Record to capture the display under the mouse.")
                .foregroundStyle(.secondary)
            Text("Stop with ⌘⇧2 or from the menu bar. Recordings are saved to ~/Movies/Glide.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private var statusBar: some View {
        HStack {
            switch model.phase {
            case .idle: Text("Ready")
            case .starting: Text("Starting…")
            case .recording: Text("Recording…")
            case .saving: Text("Saving…")
            case .rendering: Text("Rendering…")
            case .ready: Text(model.lastRenderSummary ?? "Done")
            case .failed(let msg): Text(msg).foregroundStyle(.red)
            }
            Spacer()
            if let p = model.project {
                Text(p.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(.callout)
    }
}

struct PlayerView: NSViewRepresentable {
    let url: URL
    let version: Int

    final class Coordinator { var version = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.videoGravity = .resizeAspect
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        guard context.coordinator.version != version else { return }
        context.coordinator.version = version
        let player = AVPlayer(url: url)
        v.player = player
        player.play()
    }
}
