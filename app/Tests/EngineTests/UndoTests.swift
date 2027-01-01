import AppKit
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

/// A seeded generator, so that a failing sequence can be run again.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension FilmFileTests {
    /// Undo and redo through the document's undo manager.
    @MainActor struct UndoTests {
        let a = clipOnPaper("a.mov", frames: 100), b = clipOnPaper("b.mov", frames: 50)
        let wav = URL(fileURLWithPath: "/nowhere/a.wav"), other = URL(fileURLWithPath: "/nowhere/other.wav")

        /// In the app the run loop turns between two actions of the user. NSDocument starts to
        /// count the changes of its undo manager only once it has turned.
        private func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

        private func add(_ clip: Clip, to document: FilmDocument) throws {
            try document.perform("Add Clip") { state in
                var film = try Film.adding(clip, to: state.film)
                if state.film == nil {
                    try film.apply(.sounds(state.loose))
                    state.loose = SoundBook()
                }
                state.film = film
            }
        }

        private func edit(_ name: String, _ edit: FilmEdit, in document: FilmDocument) throws {
            try document.perform(name) { try $0.film?.apply(edit) }
        }

        private func matching(_ document: FilmDocument, _ recording: URL?, certainty: Double = 1) throws {
            let match = recording.map { SoundMatch(recording: $0, measured: .seconds(0.5), certainty: certainty) }
            try document.note { state in
                if state.film == nil {
                    try state.loose.apply(.matched([a.url: match]))
                } else {
                    try state.film?.apply(.sound(.matched([a.url: match])))
                }
            }
        }

        @Test func everyActionIsOneNamedStepAndUndoGivesBackTheExactFilm() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            var states = [document.state]
            var names: [String] = []
            func step(_ name: String, _ change: () throws -> Void) rethrows {
                try change()
                turn()
                states.append(document.state)
                names.append(name)
                #expect(manager.undoActionName == name)
            }
            try step("Add Clip") { try add(a, to: document) }
            try step("Add Clip") { try add(b, to: document) }
            try step("Split Clip") { try edit("Split Clip", .split(1, at: 40), in: document) }
            try step("Trim") { try edit("Trim", .trim(3, start: 50, count: 10), in: document) }
            try step("Move Clip") { try edit("Move Clip", .move(2, before: 1), in: document) }
            try step("Delete Clip") { try edit("Delete Clip", .delete(1), in: document) }
            try step("Change Size") { try edit("Change Size", .setSize(FrameSize(width: 4096, height: 2160)), in: document) }
            #expect(document.isDocumentEdited)

            for index in names.indices.reversed() {
                #expect(manager.undoMenuItemTitle == "Undo \(names[index])")
                manager.undo()
                #expect(document.state == states[index], "after undoing \(names[index])")
            }
            #expect(!manager.canUndo)
            #expect(!document.isDocumentEdited, "all undone: nothing to save")
            for index in names.indices {
                #expect(manager.redoMenuItemTitle == "Redo \(names[index])")
                manager.redo()
                #expect(document.state == states[index + 1], "after redoing \(names[index])")
            }
            #expect(!manager.canRedo)
        }

        @Test func aRefusedOrEmptyActionIsNoStep() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            let before = document.state
            #expect(throws: (any Error).self) { try edit("Trim", .trim(1, start: 0, count: 101), in: document) }
            try edit("Trim", .trim(1, start: 0, count: 100), in: document)
            try edit("Move Clip", .move(1, before: nil), in: document)
            #expect(document.state == before && manager.undoActionName == "Add Clip")
            manager.undo()
            #expect(!manager.canUndo)
        }

        @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
        func randomEditsAndUndosGiveBackTheExactFilm(seed: UInt64) throws {
            var random = Seeded(state: seed)
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            var past: [FilmState] = [], future: [FilmState] = []
            var done = (edits: 0, undos: 0, redos: 0, refused: 0)

            for _ in 0..<600 {
                let before = document.state
                let film = document.film
                // One id too many, and frames outside the material, to meet the refusals.
                let ids = (film?.segments.map(\.id) ?? []) + [999]
                func id() -> SegmentID { ids.randomElement(using: &random)! }
                func frame(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &random) }
                let action = frame(0...9)
                do {
                    switch action {
                    case 0: try add(frame(0...1) == 0 ? a : b, to: document)
                    case 1: try edit("Trim", .trim(id(), start: frame(-2...99), count: frame(-1...60)), in: document)
                    case 2: try edit("Split Clip", .split(id(), at: frame(0...(film?.frameCount ?? 0) + 1)), in: document)
                    case 3: try edit("Move Clip", .move(id(), before: frame(0...3) == 0 ? nil : id()), in: document)
                    case 4: try edit("Delete Clip", .delete(id()), in: document)
                    case 5, 6:
                        guard manager.canUndo else { continue }
                        manager.undo()
                        future.append(before)
                        #expect(document.state == past.removeLast(), "seed \(seed): undo")
                        done.undos += 1
                        continue
                    case 7:
                        guard manager.canRedo else { continue }
                        manager.redo()
                        past.append(before)
                        #expect(document.state == future.removeLast(), "seed \(seed): redo")
                        done.redos += 1
                        continue
                    default:
                        try edit("Change Size", .setSize(FrameSize(width: frame(1...2) * 1920, height: 2160)), in: document)
                    }
                } catch {
                    #expect(document.state == before, "seed \(seed): a refused edit changed the film")
                    done.refused += 1
                    continue
                }
                if document.state != before {
                    past.append(before)
                    future = []
                    done.edits += 1
                }
                for segment in document.film?.segments ?? [] {
                    #expect(segment.count >= 1 && segment.start >= 0
                        && segment.start + segment.count <= segment.clip.frameCount, "seed \(seed): \(segment)")
                }
                let all = document.film?.segments.map(\.id) ?? []
                #expect(Set(all).count == all.count, "seed \(seed): two segments have one id")
            }
            #expect(done.edits > 50 && done.undos > 20 && done.redos > 2 && done.refused > 20, "\(done)")
            while manager.canUndo {
                manager.undo()
                #expect(document.state == past.removeLast(), "seed \(seed): undoing the rest")
            }
            #expect(past.isEmpty && document.film == nil)
        }

        // The rule for results of background work: matching and found files are no steps,
        // and undo and redo leave them as they are now.

        @Test func aMatchThatCameAfterAStepIsNotUndoneWithIt() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            try edit("Split Clip", .split(1, at: 40), in: document)
            try matching(document, wav)
            #expect(manager.undoActionName == "Split Clip", "matching is no step")

            manager.undo()
            #expect(document.film?.segments.count == 1)
            #expect(document.film?.sounds.used(for: a.url)?.recording == wav, "the match is not lost")
            manager.undo()
            #expect(document.film == nil)
            #expect(document.looseSounds.used(for: a.url)?.recording == wav)
            manager.redo()
            manager.redo()
            #expect(document.film?.segments.count == 2)
            #expect(document.film?.sounds.used(for: a.url)?.recording == wav)
        }

        @Test func matchingAFilmWithoutClipsLeavesNothingToSave() throws {
            let document = FilmDocument()
            _ = document.undoManager
            turn()
            try document.note(unsaved: false) { try $0.loose.apply(.matched([a.url: nil])) }
            #expect(document.looseSounds[a.url] != nil && !document.isDocumentEdited)
            try add(a, to: document)
            turn()
            #expect(document.isDocumentEdited)
            try matching(document, wav)
            document.undoManager?.undo()
            #expect(document.film == nil && document.looseSounds.used(for: a.url)?.recording == wav)
        }

        @Test func aMatchThatWasReplacedIsNotBroughtBack() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            try matching(document, wav)
            try edit("Delete Clip", .delete(1), in: document)
            try matching(document, nil)
            manager.undo()
            #expect(document.film?.segments.count == 1)
            #expect(document.film?.sounds[a.url] != nil, "looked at: it has no recording")
            #expect(document.film?.sounds[a.url]?.recording == nil)
        }

        @Test func whatWasSetByHandIsUndoneAndTheMatchStays() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            try matching(document, wav, certainty: 0.2)
            let uncertain = document.state
            try edit("Confirm Recording", .sound(.confirm(clip: a.url)), in: document)
            let confirmed = document.state
            try edit("Type Offset", .sound(.type(clip: a.url, offset: 2)), in: document)
            manager.undo()
            #expect(document.state == confirmed)
            manager.undo()
            #expect(document.state == uncertain)
            #expect(document.film?.sounds.used(for: a.url) == nil, "the camera sound again")
            manager.redo()
            // Matching runs again and finds another recording: the confirmed one stays by hand.
            try matching(document, other)
            manager.undo()
            #expect(document.film?.sounds.used(for: a.url)?.recording == other)
        }

        @Test func aChoiceByHandOnAClipNeverMatchedIsUndoneToNothing() throws {
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            let before = document.state
            try edit("Choose Recording",
                     .sound(.choose(clip: a.url, recording: wav, measured: .seconds(1))), in: document)
            manager.undo()
            #expect(document.state == before)
        }

        @Test func aFoundFileStaysFoundThroughUndo() throws {
            // Finding a recording looks at the file: it has to be there.
            let folder = try TemporaryFolder()
            let newWav = folder.url.appendingPathComponent("a.wav")
            try Data("sound".utf8).write(to: newWav)
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            try add(b, to: document)
            try matching(document, wav)
            try edit("Delete Clip", .delete(2), in: document)
            try edit("Split Clip", .split(1, at: 40), in: document)
            let moved = Clip(url: URL(fileURLWithPath: "/found/a.mov"), frameCount: a.frameCount, rate: a.rate,
                             width: a.width, height: a.height, hasAudio: true, bytes: a.bytes)
            try document.found(.clip(missing: a.url, file: moved))
            try document.found(.recording(missing: wav, file: newWav))
            #expect(manager.undoActionName == "Split Clip", "finding files is no step")

            manager.undo()
            manager.undo()
            #expect(document.film?.segments.map(\.clip.url) == [moved.url, b.url])
            #expect(document.film?.sounds.used(for: moved.url)?.recording == newWav)
            #expect(document.film?.sounds[a.url] == nil)
            manager.redo()
            manager.redo()
            #expect(document.film?.segments.map(\.clip.url) == [moved.url, moved.url])
        }

        @Test func anotherFilmOrAnOlderVersionHasNothingToUndo() async throws {
            let out = try TemporaryFolder()
            let url = out.url.appendingPathComponent("farm.videoedit")
            let document = FilmDocument()
            let manager = try #require(document.undoManager)
            try add(a, to: document)
            try await document.save(to: url, ofType: FilmDocument.type, for: .saveAsOperation)
            try edit("Delete Clip", .delete(1), in: document)
            try document.revert(toContentsOf: url, ofType: FilmDocument.type)
            #expect(document.film?.segments.count == 1)
            #expect(!manager.canUndo && !manager.canRedo)
        }
    }
}
