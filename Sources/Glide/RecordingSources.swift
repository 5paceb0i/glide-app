import AVFoundation
import GlideCore
import SwiftUI

/// Toolbar toggles for what gets recorded besides the screen: system audio, microphone, camera.
struct RecordingSources: View {
    @EnvironmentObject var model: AppModel
    @State private var mics: [CaptureDevices.Device] = []
    @State private var cameras: [CaptureDevices.Device] = []

    var body: some View {
        HStack(spacing: 4) {
            Toggle(isOn: $model.recordingOptions.systemAudio) {
                Image(systemName: model.recordingOptions.systemAudio ? "speaker.wave.2.fill" : "speaker.slash")
            }
            .help(model.recordingOptions.systemAudio ? "System audio: on" : "System audio: off")

            deviceMenu(on: model.recordingOptions.microphone,
                       onIcon: "mic.fill", offIcon: "mic.slash",
                       title: "Microphone", devices: mics,
                       selected: model.recordingOptions.microphoneID ?? CaptureDevices.defaultMicrophoneID,
                       toggle: { model.setMicrophone(enabled: $0) },
                       choose: { model.recordingOptions.microphoneID = $0; model.setMicrophone(enabled: true) })

            deviceMenu(on: model.recordingOptions.camera,
                       onIcon: "video.fill", offIcon: "video.slash",
                       title: "Camera", devices: cameras,
                       selected: model.recordingOptions.cameraID ?? CaptureDevices.defaultCameraID,
                       toggle: { model.setCamera(enabled: $0) },
                       choose: { model.recordingOptions.cameraID = $0; model.setCamera(enabled: true) })
        }
        .toggleStyle(.button)
        .disabled(model.isBusy)
        .onAppear(perform: refreshDevices)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refreshDevices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refreshDevices() }
    }

    private func refreshDevices() {
        mics = CaptureDevices.microphones
        cameras = CaptureDevices.cameras
    }

    private func deviceMenu(on: Bool, onIcon: String, offIcon: String, title: String, devices: [CaptureDevices.Device],
                            selected: String?, toggle: @escaping (Bool) -> Void, choose: @escaping (String) -> Void) -> some View {
        Menu {
            Button(on ? "Turn \(title) Off" : "Turn \(title) On") { toggle(!on) }
            Divider()
            if devices.isEmpty { Text("No \(title.lowercased()) found") }
            ForEach(devices) { d in
                Button { choose(d.id) } label: {
                    if on && d.id == selected { Label(d.name, systemImage: "checkmark") } else { Text(d.name) }
                }
            }
        } label: {
            Image(systemName: on ? onIcon : offIcon)
        } primaryAction: {
            toggle(!on)
        }
        .menuStyle(.button)
        .fixedSize()
        .help("\(title): \(on ? "on" : "off") (click to toggle, hold for devices)")
    }
}
