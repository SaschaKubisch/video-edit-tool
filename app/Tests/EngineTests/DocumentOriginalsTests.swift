import AppKit
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

/// Invariant I1 for the film file: it is never written into a folder that holds originals,
/// by any way a document is written, and however that folder is spelled or reached.
extension FilmFileTests {
    struct OriginalsTests {
        init() { registerProfessionalFormats() }

        /// `root/card` holds a clip of the film; `root/films` is an ordinary folder.
        @MainActor private func card() async throws -> (root: TemporaryFolder, card: URL, films: URL, film: Film) {
            let root = try TemporaryFolder()
            let card = root.url.appendingPathComponent("card"), films = root.url.appendingPathComponent("films")
            for folder in [card, films, card.appendingPathComponent("below")] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let url = card.appendingPathComponent("a.mov")
            try await TestClips.write(to: url, frames: 24, width: 320, height: 180, fps: 24)
            var film = Film(rate: FrameRate(24, 1))
            try film.apply(.append(try await openClip(url), start: 0, count: 24))
            return (root, card, films, film)
        }

        @MainActor private func isRefused(_ film: Film?, at url: URL,
                                          operation: NSDocument.SaveOperationType = .saveAsOperation,
                                          protecting protected: [URL] = []) async -> Bool {
            do {
                try await save(film, to: url, operation: operation, protecting: protected)
                return false
            } catch {
                return error.localizedDescription.contains("holds original recordings")
            }
        }

        @MainActor @Test(arguments: ["card", "Card", "CARD/Below", "card/below", "link", "link/below", "films/../card"])
        func theFilmIsNotSavedNextToOriginals(place: String) async throws {
            let (root, card, _, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            try FileManager.default.createSymbolicLink(at: root.url.appendingPathComponent("link"),
                                                       withDestinationURL: card)
            let before = try tree(card)

            let refused = await isRefused(film, at: URL(fileURLWithPath: root.url.path + "/" + place + "/farm.videoedit"))

            #expect(refused)
            #expect(try tree(card) == before)
        }

        @MainActor @Test func aLinkThatLeadsIntoTheOriginalsIsRefused() async throws {
            let (root, card, films, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let inside = card.appendingPathComponent("old.videoedit")
            try Data("old".utf8).write(to: inside)
            let link = films.appendingPathComponent("farm.videoedit")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
            let before = try tree(card)

            #expect(await isRefused(film, at: link))
            #expect(try tree(card) == before)
        }

        @MainActor @Test func aFolderWithASoundRecordingOrTheOpenFolderIsRefused() async throws {
            let (root, _, films, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let recorder = root.url.appendingPathComponent("recorder")
            try FileManager.default.createDirectory(at: recorder, withIntermediateDirectories: false)
            try Data("sound".utf8).write(to: recorder.appendingPathComponent("zoom.WAV"))

            // Also a film without clips: the rule is about the folder.
            #expect(await isRefused(nil, at: recorder.appendingPathComponent("farm.videoedit")))
            #expect(await isRefused(film, at: films.appendingPathComponent("farm.videoedit"), protecting: [films]))
            #expect(try FileManager.default.contentsOfDirectory(atPath: films.path).isEmpty)
            try await save(film, to: films.appendingPathComponent("farm.videoedit"))
        }

        @MainActor @Test(arguments: [NSDocument.SaveOperationType.saveOperation.rawValue,
                                     NSDocument.SaveOperationType.saveAsOperation.rawValue,
                                     NSDocument.SaveOperationType.saveToOperation.rawValue,
                                     NSDocument.SaveOperationType.autosaveInPlaceOperation.rawValue,
                                     NSDocument.SaveOperationType.autosaveElsewhereOperation.rawValue,
                                     NSDocument.SaveOperationType.autosaveAsOperation.rawValue])
        func noWayOfSavingWritesNextToOriginals(operation: UInt) async throws {
            let (root, card, _, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let before = try tree(card)
            let kind = try #require(NSDocument.SaveOperationType(rawValue: operation))

            #expect(await isRefused(film, at: card.appendingPathComponent("farm.videoedit"), operation: kind))
            #expect(try tree(card) == before)
        }

        /// The check also stands where NSDocument writes without going through `save(to:)`.
        @MainActor @Test func theWriteItselfRefuses() async throws {
            let (root, card, _, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let document = FilmDocument()
            document.film = film
            let before = try tree(card)

            #expect(throws: (any Error).self) {
                try document.writeSafely(to: card.appendingPathComponent("farm.videoedit"), ofType: FilmDocument.type,
                                         for: .saveOperation)
            }
            #expect(try tree(card) == before)
        }

        /// A film saved in a good place, whose folder later receives a recording.
        @MainActor @Test func aFolderThatLaterReceivesOriginalsIsNotAutosavedInto() async throws {
            let (root, _, films, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let url = films.appendingPathComponent("farm.videoedit")
            let document = FilmDocument()
            document.film = film
            try await document.save(to: url, ofType: FilmDocument.type, for: .saveAsOperation)
            try document.checkAutosavingSafety()
            try Data("sound".utf8).write(to: films.appendingPathComponent("zoom.wav"))
            try document.film?.apply(.setSize(FrameSize(width: 4096, height: 2160)))
            document.updateChangeCount(.changeDone)
            let before = try tree(films)

            #expect(throws: (any Error).self) { try document.checkAutosavingSafety() }
            await #expect(throws: (any Error).self) {
                try await document.autosave(withImplicitCancellability: false)
            }
            await #expect(throws: (any Error).self) {
                try await document.save(to: url, ofType: FilmDocument.type, for: .saveOperation)
            }

            #expect(try tree(films) == before)
            #expect(document.isDocumentEdited, "the change is not lost")
        }

        @MainActor @Test func theFilmIsNotMovedOrLockedNextToOriginals() async throws {
            let (root, card, films, film) = try await card()
            defer { withExtendedLifetime(root) {} }
            let url = films.appendingPathComponent("farm.videoedit")
            let document = FilmDocument()
            document.film = film
            try await document.save(to: url, ofType: FilmDocument.type, for: .saveAsOperation)
            let before = try tree(card)

            await #expect(throws: (any Error).self) {
                try await document.move(to: card.appendingPathComponent("farm.videoedit"))
            }
            #expect(try tree(card) == before)
            #expect(FileManager.default.fileExists(atPath: url.path))

            try Data("sound".utf8).write(to: films.appendingPathComponent("zoom.wav"))
            let later = try tree(films)
            for act in [document.lock(completionHandler:), document.unlock(completionHandler:)]
                as [((((any Error)?) -> Void)?) -> Void] {
                var refused = false
                act { (error: (any Error)?) in refused = error != nil }
                #expect(refused)
            }
            #expect(try tree(films) == later)
        }
    }
}
