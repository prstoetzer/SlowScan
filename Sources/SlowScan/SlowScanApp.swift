import AppKit
import SwiftUI

@main
struct SlowScanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("SlowScan", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 680)
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 1180, height: 820)
        .commands { SlowScanCommands(model: model) }

        Window("Gallery", id: "gallery") {
            GalleryView()
                .environment(model)
        }
        .defaultSize(width: 980, height: 640)

        Window("SSTV Modes", id: "modes") {
            ModeTableView()
        }
        .defaultSize(width: 820, height: 600)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when SlowScan runs as a bare executable (swift run) rather than an .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }
}

struct SlowScanCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Image to Transmit…") { model.openTXImagePanel() }
                .keyboardShortcut("o")
            Button("Decode Audio File…") { model.openAudioFilePanel() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Save Received Picture As…") { model.saveRXImageAs() }
                .keyboardShortcut("s")
            Button("Export Transmission as WAV…") { model.exportTXWAV() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Record Receive Audio…") { model.toggleRecording() }
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Paste Image to Transmit") { model.pasteTXImage() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("Copy Received Picture") { model.copyRXImage() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandMenu("Station") {
            Button("Start/Stop Listening") { model.toggleListening() }
                .keyboardShortcut("l")
            Button("Start Receiving Selected Mode") { model.forceStart() }
                .keyboardShortcut("r")
            Button("Stop Receiving") { model.stopReception() }
            Divider()
            Button("Transmit") { model.transmit() }
                .keyboardShortcut("t")
            Button("Tune") { model.tune() }
            Button("Stop") { model.stopAll() }
                .keyboardShortcut(".")
            Divider()
            Button("Connect Radio") { model.rig.connect() }
                .keyboardShortcut("k")
            Button("Disconnect Radio") { model.rig.disconnect() }
        }
        CommandGroup(before: .windowList) {
            Button("Gallery") { openWindow(id: "gallery") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("SSTV Modes") { openWindow(id: "modes") }
            Divider()
        }
    }
}
