import AppKit
import Engine

/// What an undo step gives back: the film, and the sound set before its first clip.
public struct FilmState: Equatable, Sendable {
    public var film: Film?
    public var loose: SoundBook
    public var looseColour = FilmColour()
}

/// Undo and redo, on the document's undo manager, so that the Edit menu names each step.
///
/// The rule: a step is one thing the user did. What matching found and where moved files
/// are is no step, and undo and redo leave it as it is now.
extension FilmDocument {
    public var state: FilmState { FilmState(film: film, loose: looseSounds, looseColour: looseColour) }

    /// One action of the user. An action that is refused or changes nothing is no step.
    public func perform(_ name: String, _ change: (inout FilmState) throws -> Void) rethrows {
        let before = state
        var after = before
        try change(&after)
        guard after != before, let manager = undoManager else { return }
        // Each action is a step of its own, also when two come in one turn of the run loop.
        // Grouping stays by event for everyone else, such as a text field.
        let alone = manager.groupingLevel == 0
        if alone { manager.groupsByEvent = false }
        manager.beginUndoGrouping()
        keep(before, named: name, in: manager)
        manager.endUndoGrouping()
        if alone { manager.groupsByEvent = true }
        set(after)
        updateChangeCount(.changeDone)
    }

    /// A result of background work: it changes the film and is no step. With `unsaved` false
    /// the document is not marked for it: what matching found for a film without clips can
    /// be found again.
    public func note(unsaved: Bool = true, _ change: (inout FilmState) throws -> Void) rethrows {
        var after = state
        try change(&after)
        guard after != state else { return }
        set(after)
        if unsaved { updateChangeCount(.changeDone) }
    }

    /// A file that was found elsewhere: the film and every earlier state of it use it.
    public func found(_ move: FileMove) throws {
        try note { state in
            switch move {
            case .clip(let missing, let file): try state.film?.apply(.relink(missing: missing, file: file))
            case .recording(let missing, let file):
                if state.film == nil {
                    try state.loose.apply(.relink(missing: missing, file: file))
                } else {
                    try state.film?.apply(.sound(.relink(missing: missing, file: file)))
                }
            }
        }
        moves.append(move)
    }

    /// For a film that was read again: its steps were of the one before.
    func forgetSteps() {
        undoManager?.removeAllActions()
        moves = []
    }

    private func set(_ state: FilmState) {
        film = state.film
        looseSounds = state.loose
        looseColour = state.looseColour
    }

    private func keep(_ earlier: FilmState, named name: String, in manager: UndoManager) {
        manager.registerUndo(withTarget: self) { document in
            // The undo manager of a document is used on the main thread only.
            MainActor.assumeIsolated { document.go(back: earlier, named: name) }
        }
        manager.setActionName(name)
    }

    private func go(back earlier: FilmState, named name: String) {
        guard let manager = undoManager else { return }
        let now = state
        keep(now, named: name, in: manager)  // while undoing, this is the redo
        set(restored(earlier, now: now))
        updateChangeCount(manager.isUndoing ? .changeUndone : .changeRedone)
        stepped?()
    }

    private func restored(_ earlier: FilmState, now: FilmState) -> FilmState {
        let sounds = now.film?.sounds ?? now.loose
        guard let target = earlier.film else {
            var loose = earlier.loose
            for move in moves {
                switch move {
                case .clip(let missing, let file): loose.moveClip(missing, to: file.url)
                case .recording(let missing, let file): loose.moveRecording(missing, to: file)
                }
            }
            return FilmState(film: nil, loose: loose.keepingFacts(of: sounds), looseColour: earlier.looseColour)
        }
        var film = now.film
        if film == nil {
            film = Film(rate: target.rate)
            try? film?.apply(.sounds(sounds))
        }
        try? film?.apply(.restore(target, moved: moves))
        return FilmState(film: film, loose: SoundBook())
    }
}
