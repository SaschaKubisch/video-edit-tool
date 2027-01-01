import AppKit
import Engine
import FilmDocuments
import SwiftUI
import UniformTypeIdentifiers

/// The app has one window and one film in it. Another film takes its place after the one
/// there was saved, or was asked about.
extension AppModel {
    /// A film the Finder asked for before the window was there.
    private static var waiting: URL?
    private static var opener: ((URL) -> Void)?

    static func openFromOutside(_ url: URL) {
        if let opener { opener(url) } else { waiting = url }
    }

    func windowAppeared(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        AppModel.opener = { [weak self] in self?.openFilm($0) }
        FilmDocument.makeWindows = { [weak self] in self?.windows(for: $0) }
        // macOS may have brought back an unsaved film already, and with it an empty one it
        // still had a note of. The one with something in it gets the window.
        let restored = NSDocumentController.shared.documents.compactMap { $0 as? FilmDocument }
            .filter { !$0.isInViewingMode }
        let chosen = restored.first { !$0.isBlank } ?? restored.first
        restored.filter { $0 !== chosen && $0.isBlank }.forEach { $0.close() }
        show(document ?? chosen ?? untitled())
        if let url = AppModel.waiting {
            AppModel.waiting = nil
            openFilm(url)
        }
    }

    /// Called by NSDocument: for a film it brought back, and for an old version it shows in
    /// the version browser.
    private func windows(for document: FilmDocument) {
        if document.isInViewingMode {
            let version = NSWindow(contentViewController: NSHostingController(rootView: VersionView(film: document.film)))
            document.addWindowController(NSWindowController(window: version))
        } else if document.isBlank, self.document?.isBlank == false {
            // The same empty one, when it comes after the window.
            DispatchQueue.main.async { document.close() }
        } else if window != nil {
            // Not now: "Duplicate" calls this while the old document is busy, and asking that
            // document to close from inside would wait for itself.
            DispatchQueue.main.async { [weak self] in self?.replaceDocument(with: document) }
        }
    }

    private func untitled() -> FilmDocument {
        let new = FilmDocument()
        new.fileType = FilmDocument.type
        return new
    }

    private func show(_ new: FilmDocument) {
        if let old = document, old !== new {
            // The window stays; only the document goes.
            old.windowControllers.forEach(old.removeWindowController)
            old.close()
        }
        document = new
        if !NSDocumentController.shared.documents.contains(new) { NSDocumentController.shared.addDocument(new) }
        new.protected = { [weak self] in self?.folder.url.map { [$0] } ?? [] }
        new.reverted = { [weak self, weak new] in
            guard let self, let new, self.document === new else { return }
            self.load(new.film)
            self.checkClips()
        }
        new.renamed = { [weak self] in self?.documentRenamed() }
        new.stepped = { [weak self, weak new] in
            guard let self, self.document === new else { return }
            self.stepped()
        }
        if let window, new.windowControllers.isEmpty { new.addWindowController(NSWindowController(window: window)) }
        window?.isDocumentEdited = new.isDocumentEdited
        load(new.film)
        documentRenamed()
        checkClips()
    }

    private func documentRenamed() {
        documentName = document?.displayName ?? "Video Edit"
        recentFilms = NSDocumentController.shared.recentDocumentURLs
    }

    func replaceDocument(with new: FilmDocument) {
        guard let old = document, old !== new else { return show(new) }
        old.confirmClose { [weak self] closes in
            if closes { self?.show(new) } else { new.close() }
        }
    }

    func newFilm() { replaceDocument(with: untitled()) }

    func openFilm(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { [weak self] opened, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let film = opened as? FilmDocument { return self.replaceDocument(with: film) }
                let alert = NSAlert()
                alert.messageText = "\(url.lastPathComponent) could not be opened."
                alert.informativeText = (error as NSError?)?.localizedFailureReason ?? error?.localizedDescription
                    ?? "It is not a film of this app."
                if let window = self.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            }
        }
    }

    func chooseFilm() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(exportedAs: FilmDocument.type)]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openFilm(url) }
    }

    /// A drop on the window: a film, or a folder of recordings.
    func drop(_ url: URL) {
        if url.pathExtension.lowercased() == FilmDocument.fileExtension { openFilm(url) } else { open(url) }
    }

    /// Looks for the files of a film that was just loaded. Until it is known, each counts as
    /// missing, so that no other file at the recorded place is played or exported.
    func checkClips() {
        guard let film, let document else { return }
        missing = film.clips.map { MissingClip(clip: $0, reason: "Looking for the file.") }
        lostRecordings = missingRecordings(of: film)
        Task {
            let found = await missingClips(of: film)
            guard self.document === document else { return }
            missing = found
        }
    }

    func chooseClipFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Find"
        panel.message = "Choose the folder that holds the missing files. Nothing in it is changed."
        if panel.runModal() == .OK, let url = panel.url { Task { await findMissing(in: url) } }
    }

    /// Takes the files of the folder that fit; the others stay listed with the reason.
    func findMissing(in folder: URL) async {
        let document = document
        do {
            let search = try await findClips(missing.map(\.clip), in: folder)
            guard self.document === document else { return }
            for found in search.found {
                try relink(found.missing.url, to: found.file)
                missing = gone.filter { $0.id != found.missing.url }
            }
            missing = gone.map { clip in search.refused.first { $0.id == clip.id } ?? clip }
            // Then the recordings: those of the clips just found are the film's now.
            let recordings = try findRecordings(lostRecordings, in: folder)
            for found in recordings.found { try editSound(.relink(missing: found.missing, file: found.file)) }
            lostRecordings = lostRecordings.map { lost in recordings.refused.first { $0.id == lost.id } ?? lost }
            let nothing = search.found.isEmpty && search.refused.isEmpty && recordings.found.isEmpty
                && recordings.refused.isEmpty
            searchNotice = nothing ? "No file with a missing name is in \(folder.lastPathComponent)." : nil
        } catch {
            searchNotice = describe(error)
        }
    }

    /// For the smoke and check runs, which end without quitting and have their own app
    /// identity: removes the autosaved copies of the films they made.
    func discardDraft() {
        for document in NSDocumentController.shared.documents {
            if document.fileURL == nil, let draft = document.autosavedContentsFileURL {
                try? FileManager.default.removeItem(at: draft)
            }
            document.updateChangeCount(.changeCleared)
        }
    }
}
