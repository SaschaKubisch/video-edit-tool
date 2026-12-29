import Engine
import SwiftUI

@main
struct EditorApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var model = AppModel()

    init() { registerProfessionalFormats() }

    var body: some Scene {
        Window("Video Edit", id: "main") {
            MainView(model: model)
                .task { await Smoke.runIfAsked(model) }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder...") { model.chooseFolder() }.keyboardShortcut("o")
            }
            CommandGroup(after: .sidebar) {
                Button(model.chatVisible ? "Hide Chat" : "Show Chat") { model.chatVisible.toggle() }
                    .keyboardShortcut("0", modifiers: [.command, .option])
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
