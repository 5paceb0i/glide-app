import GlideCore
import SwiftUI

@main
struct GlideApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("Glide", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CheckForUpdatesCommand(updater: Updater.shared)
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                Button("Redo") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandGroup(replacing: .newItem) {
                Button("New Recording…") { model.showRecordingBar() }
                    .keyboardShortcut("n", modifiers: [.command])
                    .disabled(model.isBusy)
                Button(model.isRecording ? "Stop Recording" : "Record Now") {
                    Task { await model.toggleRecording() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("Open Project…") { model.openProject() }
                    .keyboardShortcut("o", modifiers: [.command])
                Divider()
                Button("Export…") { model.showExportSheet = true }
                    .keyboardShortcut("e", modifiers: [.command])
                    .disabled(model.project == nil)
                Button("Copy Video to Clipboard") { model.export(to: .clipboard) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(model.project == nil)
            }
        }

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.isRecording ? "record.circle.fill" : "record.circle")
        }
    }
}

private struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.isRecording {
            Button("Stop Recording  (⌘⇧2)") { Task { await model.stopRecording() } }
        } else {
            Button("New Recording…") { model.showRecordingBar() }
                .disabled(model.isBusy)
        }
        Divider()
        Button("Show Glide") { model.showMainWindow() }
        Button("Quit Glide") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Clicking the Dock icon brings the editor back (the app may be showing only the recording bar).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            if !model.mainWindowVisible && !model.isBusy { model.showMainWindow() }
        }
        return false
    }
}
