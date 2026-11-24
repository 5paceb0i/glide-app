import AVFoundation
import GlideCore
import SwiftUI

/// Recording bar toggles for what gets recorded besides the screen: system audio, microphone,
/// camera. Mic and camera have a chevron menu to choose the device.
struct RecordingSources: View {
    @EnvironmentObject var model: AppModel
    @State private var mics: [CaptureDevices.Device] = []
    @State private var cameras: [CaptureDevices.Device] = []

    var body: some View {
        HStack(spacing: 4) {
            SourceToggle(on: model.recordingOptions.systemAudio, onIcon: "speaker.wave.2.fill", offIcon: "speaker.slash",
                         help: "System audio") {
                withAnimation(Theme.hoverAnimation) { model.recordingOptions.systemAudio.toggle() }
            }

            SourceToggle(on: model.recordingOptions.microphone, onIcon: "mic.fill", offIcon: "mic.slash",
                         help: "Microphone") { model.setMicrophone(enabled: !model.recordingOptions.microphone) }
            DeviceMenu(title: "Microphone", devices: mics,
                       selected: model.recordingOptions.microphone ? (model.recordingOptions.microphoneID ?? CaptureDevices.defaultMicrophoneID) : nil) {
                model.recordingOptions.microphoneID = $0
                model.setMicrophone(enabled: true)
            }

            SourceToggle(on: model.recordingOptions.camera, onIcon: "video.fill", offIcon: "video.slash",
                         help: "Camera") { model.setCamera(enabled: !model.recordingOptions.camera) }
            DeviceMenu(title: "Camera", devices: cameras,
                       selected: model.recordingOptions.camera ? (model.recordingOptions.cameraID ?? CaptureDevices.defaultCameraID) : nil) {
                model.recordingOptions.cameraID = $0
                model.setCamera(enabled: true)
            }
        }
        .disabled(model.isBusy)
        .onAppear(perform: refreshDevices)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refreshDevices() }
    }

    private func refreshDevices() {
        mics = CaptureDevices.microphones
        cameras = CaptureDevices.cameras
    }
}

/// Round icon toggle: accent-filled when on, muted when off.
private struct SourceToggle: View {
    let on: Bool
    let onIcon: String
    let offIcon: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: on ? onIcon : offIcon)
                .font(.system(size: 14, weight: .regular))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? Color.white : hovering ? Color.primary : Theme.textMuted)
                .frame(width: 34, height: 34)
                .background(Circle().fill(on ? Theme.accent.opacity(hovering ? 0.88 : 1) : hovering ? Theme.hover : Theme.pressed.opacity(0.6)))
                .overlay(Circle().strokeBorder(on ? Color.white.opacity(0.15) : Theme.border))
                .scaleEffect(hovering ? 1.06 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .hoverState($hovering)
        .pointerCursor()
        .help("\(help): \(on ? "on" : "off")")
    }
}

/// Chevron that opens a menu of devices.
private struct DeviceMenu: View {
    let title: String
    let devices: [CaptureDevices.Device]
    /// The device in use (nil when the source is off).
    let selected: String?
    let choose: (String) -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            Section(title) {
                if devices.isEmpty { Text("No \(title.lowercased()) found") }
                ForEach(devices) { d in
                    Button { choose(d.id) } label: {
                        if d.id == selected { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovering ? Color.primary : Theme.textMuted)
                .frame(width: 16, height: 34)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverState($hovering)
        .pointerCursor()
        .help("Choose \(title.lowercased())")
    }
}
