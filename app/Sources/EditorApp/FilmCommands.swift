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
        CommandGroup(replacing: .undoRedo) {
            Button(model.undoTitle) { model.undo() }.keyboardShortcut("z")
            Button(model.redoTitle) { model.undo(redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        // No item is ever greyed out: SwiftUI brings a menu up to date when it is opened, so
        // the shortcut of an item that was greyed out then would stay dead. The actions
        // themselves do nothing where there is nothing to do.
        CommandMenu("Timeline") {
            Button("Split at Playhead") { model.splitAtPlayhead() }.keyboardShortcut("s", modifiers: [])
            Button("Trim Start to Playhead") { model.trimToPlayhead(.start) }.keyboardShortcut("i", modifiers: [])
            Button("Trim End to Playhead") { model.trimToPlayhead(.end) }.keyboardShortcut("o", modifiers: [])
            Button("Delete Clip") { model.deleteSelected() }.keyboardShortcut(.delete, modifiers: [])
            Button("Move Clip Earlier") { model.moveSelected(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Move Clip Later") { model.moveSelected(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Divider()
            Toggle("Snapping", isOn: Bindable(model).snapping).keyboardShortcut("n", modifiers: [])
            Button("Zoom In") { model.zoomIn() }.keyboardShortcut("+")
            Button("Zoom Out") { model.zoomOut() }.keyboardShortcut("-")
            Button("Zoom to Fit") { model.zoomToFit() }.keyboardShortcut("0")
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
