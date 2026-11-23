import GlideCore
import SwiftUI

@main
struct GlideApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Glide", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!model.canUndo)
                Button("Redo") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo)
            }
            CommandGroup(replacing: .newItem) {
                Button(model.isRecording ? "Stop Recording" : "Record") {
                    Task { await model.toggleRecording() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("Open Project…") { model.openProject() }
                    .keyboardShortcut("o", modifiers: [.command])
                Divider()
                Button("Export…") { model.chooseExportFile() }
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
            Button("Record") { Task { await model.startRecording() } }
                .disabled(model.isBusy)
        }
        Divider()
        Button("Show Glide") { model.showMainWindow() }
        Button("Quit Glide") { NSApp.terminate(nil) }
    }
}
