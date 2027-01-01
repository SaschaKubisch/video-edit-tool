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
            FilmCommands(model: model)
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
        keepKeysForTextFields()
        // When macOS brings back an unsaved film at launch, AppKit asks for no first window
        // and SwiftUI opens none. Ask SwiftUI for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                _ = NSApp.delegate?.applicationOpenUntitledFile?(NSApp)
            }
        }
    }

    /// The shortcuts without Command are menu keys, which would take the key from a text
    /// field. While one is being typed into, they go to it.
    private func keepKeysForTextFields() {
        let shortcuts: Set<String> = [" ", "e", "s", "i", "o", "n", "\u{7F}", "\u{F728}"]
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]), shortcuts.contains(key)
            else { return event }
            // Monitors are called on the main thread.
            nonisolated(unsafe) let pressed = event
            let typed = MainActor.assumeIsolated {
                guard let text = pressed.window?.firstResponder as? NSTextView, text.isEditable else { return false }
                text.keyDown(with: pressed)
                return true
            }
            return typed ? nil : event
        }
    }

    /// The window makes the first document; AppKit need not.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// A film opened from the Finder or the Dock.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.last { AppModel.openFromOutside(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
