import AppKit
import SwiftUI

/// The File menu of a Mac document app.
struct FilmCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Film") { model.newFilm() }.keyboardShortcut("n")
            Button("Open Film...") { model.chooseFilm() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(model.recentFilms, id: \.self) { url in
                    Button(url.lastPathComponent) { model.openFilm(url) }
                }
                Divider()
                Button("Clear Menu") {
                    NSDocumentController.shared.clearRecentDocuments(nil)
                    model.recentFilms = []
                }
                .disabled(model.recentFilms.isEmpty)
            }
            Button("Open Folder...") { model.chooseFolder() }.keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
            Button("Save") { model.document?.save(nil) }.keyboardShortcut("s")
            Button("Duplicate") { model.document?.duplicate(nil) }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Save As...") { model.document?.saveAs(nil) }
                .keyboardShortcut("s", modifiers: [.command, .option, .shift])
            Button("Rename...") { model.document?.rename(nil) }
            Button("Move To...") { model.document?.move(nil) }
            Menu("Revert To") {
                Button("Last Saved Version") { model.document?.revertToSaved(nil) }
                Button("Browse All Versions...") { model.document?.browseVersions(nil) }
            }
        }
    }
}
