import AppKit
import Engine
import FilmDocuments

/// The save and relink part of the smoke run, on its own: `smoke.sh relink`. `work` is a
/// temporary folder with the generated clips in `clips`, a file of the wrong length named
/// a.mov in `wrong`, and an empty `out` to save into.
extension Smoke.Run {
    private var sheet: NSWindow? { window?.attachedSheet }

    private func files(_ folder: URL) -> [String] {
        let manager = FileManager.default
        return ((try? manager.subpathsOfDirectory(atPath: folder.path)) ?? []).sorted().map { name in
            let attributes = try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return "\(name) \(attributes?[.size] ?? 0) \(attributes?[.modificationDate] ?? "")"
        }
    }

    private func buttons(_ view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }

    /// Answers the sheet on the window the way a click on `title` would.
    private func press(_ title: String) async throws {
        guard let open = sheet else { throw Failure("no sheet to answer with \(title)") }
        if title == "Cancel", let panel = open as? NSSavePanel {
            panel.cancel(nil)
        } else if let button = buttons(open.contentView).first(where: { $0.title == title }) {
            button.performClick(nil)
        } else {
            throw Failure("the sheet has no button \(title): \(buttons(open.contentView).map(\.title))")
        }
        try await wait("the sheet to go") { sheet == nil }
    }

    private func words(_ view: NSView?) -> String {
        guard let view else { return "" }
        let own = (view as? NSTextField)?.stringValue ?? ""
        return ([own] + view.subviews.map { words($0) }).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func saveAs(_ url: URL) async throws {
        try await model.document?.save(to: url, ofType: FilmDocument.type, for: .saveAsOperation)
    }

    /// First half of the crash check: an unsaved film, autosaved, and the app killed.
    mutating func crash(clips: URL) async throws {
        try await wait("the document") { model.document != nil }
        // A run that was stopped may have left an unsaved film to this identity.
        model.discardDraft()
        model.newFilm()
        try await wait("an empty film") { model.film == nil }
        model.open(clips)
        try await wait("the folder") { if case .read = model.folder { true } else { false } }
        model.selection = model.entries.first { $0.name == "a.mov" }?.url
        try await wait("a.mov in the viewer") { model.viewer.state == .ready }
        model.addToTimeline()
        try await model.document?.autosave(withImplicitCancellability: false)
        check(model.document?.autosavedContentsFileURL != nil, "crash: the unsaved film is autosaved; the app is killed")
        guard failures.isEmpty else { return }
        fflush(stdout)
        // macOS notes what to bring back a moment after the autosave.
        try await Task.sleep(for: .seconds(8))
        kill(getpid(), SIGKILL)
    }

    /// Second half: the next start has a window with that film in it.
    mutating func restored() async throws {
        try await wait("the film to come back") { model.film != nil }
        try await wait("the search for its clips") { model.missing.first?.reason.hasPrefix("Looking") != true }
        check(model.missing.isEmpty, "after the kill: no clip is missing \(model.missing.map(\.reason))")
        check(model.film?.frameCount == 120 && model.document?.fileURL == nil,
              "after the kill: the window is there with the unsaved film, \(model.documentName)")
        try await shot("walkthrough-36-restored")
    }

    mutating func relinking(work: URL) async throws {
        let recentBefore = NSDocumentController.shared.recentDocumentURLs
        defer {
            // The run's films leave the recent list; what was in it before stays.
            NSDocumentController.shared.clearRecentDocuments(nil)
            recentBefore.reversed().forEach(NSDocumentController.shared.noteNewRecentDocumentURL)
        }
        // So that a run that is stopped has said how far it got.
        setvbuf(stdout, nil, _IOLBF, 0)
        window?.isRestorable = false
        let clips = work.appendingPathComponent("clips"), out = work.appendingPathComponent("out")
        let wrong = work.appendingPathComponent("wrong"), moved = work.appendingPathComponent("moved")
        let film = out.appendingPathComponent("farm day.videoedit")

        try await wait("the document") { model.document != nil }
        check(model.documentName.hasPrefix("Untitled") && model.film == nil, "start: \(model.documentName), no film")
        model.open(clips)
        try await wait("the folder") { if case .read = model.folder { true } else { false } }
        let originals = files(clips)
        for name in ["a.mov", "c.mp4"] {
            model.selection = model.entries.first { $0.name == name }?.url
            try await wait("\(name) in the viewer") { model.viewer.state == .ready }
            model.addToTimeline()
        }
        check(model.film?.frameCount == 168 && model.document?.isDocumentEdited == true,
              "a new film with two clips is marked unsaved")
        try await shot("walkthrough-26-unsaved")

        let fileMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "File" }?.submenu
        fileMenu?.update()
        let titles = fileMenu?.items.map(\.title).filter { !$0.isEmpty } ?? []
        check(["New Film", "Open Film...", "Open Recent", "Open Folder...", "Close", "Save", "Duplicate",
               "Save As...", "Rename...", "Move To...", "Revert To"].allSatisfy(titles.contains),
              "File menu: \(titles)")

        // What macOS does by itself with a film that was never saved.
        guard let untitled = model.document else { throw Failure("no document") }
        try await untitled.autosave(withImplicitCancellability: false)
        let draft = untitled.autosavedContentsFileURL
        check(draft.map { !$0.path.hasPrefix(clips.path) && FileManager.default.fileExists(atPath: $0.path) } == true,
              "autosave of the unsaved film: \(draft?.path ?? "none")")
        check(files(clips) == originals, "invariant I1: autosaving wrote nothing next to the originals")

        // Closing and quitting with a film that was never saved.
        window?.performClose(nil)
        try await wait("the question on closing") { sheet != nil }
        check(true, "close: asks before the unsaved film is lost (\(words(sheet?.contentView).prefix(90)))")
        try await shot("walkthrough-27-close-asks")
        try await press("Cancel")
        check(window?.isVisible == true && model.document === untitled && model.film?.frameCount == 168,
              "close: Cancel keeps the window and the film")
        // From a timer, as from the menu: a quit that asks runs its own loop.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.1)
        try await wait("the question on quitting") { sheet != nil }
        check(true, "quit: asks before the unsaved film is lost")
        try await press("Cancel")
        check(model.document === untitled && model.film?.frameCount == 168, "quit: Cancel keeps the app and the film")

        try await saveAs(film)
        try await wait("the title") { model.documentName.hasPrefix("farm day") }
        check(model.document?.isDocumentEdited == false && FileManager.default.fileExists(atPath: film.path),
              "saved as \(film.lastPathComponent), no unsaved mark")
        check(draft.map { !FileManager.default.fileExists(atPath: $0.path) } == true,
              "the autosaved copy of the unsaved film is gone after saving")
        check(model.recentFilms.contains { $0.lastPathComponent == film.lastPathComponent }, "open recent lists it")
        try await shot("walkthrough-28-saved")

        // Autosave in place: a change reaches the file without being asked for.
        var bytes = try Data(contentsOf: film)
        model.setFilmSize(FrameSize(width: 4096, height: 2160))
        check(model.document?.isDocumentEdited == true, "a change marks the saved film")
        try await model.document?.autosave(withImplicitCancellability: false)
        check(try Data(contentsOf: film) != bytes, "autosave writes the change into the film's file")
        check(NSFileVersion.otherVersionsOfItem(at: film) != nil, "the system keeps versions for the file")

        // AppKit keeps a copy beside the film while it writes and removes it a moment later.
        try await wait("that copy to go") { files(out).count == 1 }

        // The film's folder receives a recording: nothing more is written there.
        let sound = out.appendingPathComponent("zoom.wav")
        try Data("sound".utf8).write(to: sound)
        model.setFilmSize(.new)
        bytes = try Data(contentsOf: film)
        let listing = files(out)
        model.document?.save(nil)
        try await wait("the refusal") { sheet != nil }
        let said = words(sheet?.contentView)
        check(said.contains("original"), "Save next to a new recording is refused: \(said)")
        try await shot("walkthrough-29-save-refused")
        try await press("OK")
        try await Task.sleep(for: .seconds(1))
        check(try Data(contentsOf: film) == bytes && files(out) == listing,
              "invariant I1: nothing in that folder changed (\(Set(files(out)).symmetricDifference(listing)))")
        check(model.document?.isDocumentEdited == true, "the change is still there, marked unsaved")
        // Leaving such a film must not throw the change away without a word.
        let kept = model.document
        model.newFilm()
        try await Task.sleep(for: .seconds(3))
        check(model.document === kept && sheet != nil && (try Data(contentsOf: film)) == bytes,
              "leaving a film that cannot be saved asks first")
        if let open = sheet {
            print("smoke:        it says: \(words(open.contentView)) \(buttons(open.contentView).map(\.title))")
            try await shot("walkthrough-35-leaving-unsaved")
            let titles = buttons(open.contentView).map(\.title)
            try await press(titles.contains("Cancel") ? "Cancel" : "OK")
            try await Task.sleep(for: .seconds(1))
            print("smoke:        after that: same film \(model.document === kept), sheet \(sheet != nil), "
                + "it says \(words(sheet?.contentView)) \(buttons(sheet?.contentView).map(\.title))")
        }
        check(files(out) == listing, "invariant I1: still nothing changed in that folder")
        try FileManager.default.removeItem(at: sound)
        try await model.document?.save(to: film, ofType: FilmDocument.type, for: .saveOperation)
        check(model.document?.isDocumentEdited == false, "with the recording gone, Save works")

        model.newFilm()
        try await wait("a new film") { model.film == nil && model.document?.fileURL == nil }
        check(sheet == nil && window?.isVisible == true, "New Film after a saved one asks nothing")
        try FileManager.default.moveItem(at: clips, to: moved)

        model.openFilm(film)
        try await wait("the film") { model.film != nil && model.documentName.hasPrefix("farm day") }
        try await wait("the search") { model.missing.first?.reason.hasPrefix("Not found") == true }
        check(model.film?.frameCount == 168 && model.missing.map(\.clip.name) == ["a.mov", "c.mp4"],
              "reopened after the clips moved: the film is whole, a.mov and c.mp4 are listed as missing")
        model.movePlayhead(to: 130)
        try await Task.sleep(for: .milliseconds(300))
        check(model.playhead == 130 && model.viewer.film == nil, "missing: the playhead moves, nothing is played")
        check(ExportModel(model: model).refused == "Find the missing clips before exporting.", "missing: no export")
        check(model.document?.isDocumentEdited == false, "opening is no change")
        try await shot("walkthrough-30-missing")

        await model.findMissing(in: wrong)
        check(model.missing.count == 2 && model.missing.first?.reason.contains("another length") == true,
              "a.mov of another length is refused: \(model.missing.first?.reason ?? "")")
        check(model.document?.isDocumentEdited == false, "a refused file changes nothing")
        try await shot("walkthrough-31-wrong-file")

        await model.findMissing(in: moved)
        check(model.missing.isEmpty && model.film?.clips.allSatisfy { $0.url.path.contains("/moved/") } == true,
              "both clips are found in the chosen folder")
        check(model.document?.isDocumentEdited == true, "finding the clips is a change of the film")
        try await shot("walkthrough-32-found")
        model.movePlayhead(to: 130)
        try await wait("the film in the viewer", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
        try await Task.sleep(for: .milliseconds(500))
        check(model.viewer.film == model.film && model.playhead == 130, "found: the film plays from the new folder")
        try await shot("walkthrough-33-film-again")

        // Closing a saved film saves it; opening it again finds everything.
        model.newFilm()
        try await wait("a new film") { model.film == nil }
        model.openFilm(film)
        try await wait("the film") { model.film != nil }
        try await wait("the search") { model.missing.isEmpty }
        check(model.film?.clips.allSatisfy { $0.url.path.contains("/moved/") } == true,
              "reopened: the new places were saved, no clip is missing")

        // Duplicate, and the question when the duplicate is left.
        let saved = model.document
        model.document?.duplicate(nil)
        try await wait("the duplicate", seconds: 30) { model.document !== saved }
        check(model.document?.fileURL == nil && model.film?.frameCount == 168,
              "Duplicate: a new unsaved film with the same clips takes the window")
        model.newFilm()
        try await wait("the question on the duplicate") { sheet != nil }
        check(true, "leaving the duplicate asks whether to keep it")
        try await press("Cancel")
        check(model.film?.frameCount == 168, "Cancel keeps the duplicate")
        // The sheet's Delete button is drawn by another process and cannot be pressed from
        // here. The run removes the copy itself and goes on.
        if let copy = model.document?.autosavedContentsFileURL { try? FileManager.default.removeItem(at: copy) }
        model.document?.updateChangeCount(.changeCleared)
        model.newFilm()
        try await wait("a new film") { model.film == nil }
        model.openFilm(film)
        try await wait("the film") { model.film != nil }
        try await wait("the search") { model.missing.isEmpty }

        // A film of a newer version.
        let newer = out.appendingPathComponent("newer.videoedit")
        let text = try String(contentsOf: film, encoding: .utf8)
            .replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try Data(text.utf8).write(to: newer)
        let shown = model.document
        model.openFilm(newer)
        try await wait("the refusal") { sheet != nil }
        let refusal = words(sheet?.contentView)
        check(refusal.contains("newer version"), "a newer format is refused: \(refusal)")
        try await shot("walkthrough-34-newer-version")
        try await press("OK")
        check(try Data(contentsOf: newer) == Data(text.utf8) && model.document === shown,
              "the newer file is left as it is, the open film stays")
        check(files(moved) == originals, "invariant I1: the originals are unchanged")

        // Last: a change to a saved film, then quit. smoke.sh looks for it in the file.
        guard failures.isEmpty else { return }
        model.setFilmSize(FrameSize(width: 4096, height: 2160))
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentBefore.reversed().forEach(NSDocumentController.shared.noteNewRecentDocumentURL)
        print("smoke:        quitting with a change in a saved film")
        fflush(stdout)
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0.1)
        // Quitting closes the window, which cancels this task; a plain timer waits on.
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { done.resume() }
        }
        check(false, "quit: a saved film quits without a question")
    }
}
