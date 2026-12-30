import Foundation
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

/// Clips that moved are listed and found again; files that only share a name are refused.
extension FilmFileTests {
    @MainActor struct RelinkTests {
        init() { registerProfessionalFormats() }

        /// A film of two clips in `card`, saved and opened again after the folder was renamed.
        private func movedFilm() async throws -> (root: TemporaryFolder, film: Film, moved: URL) {
            let root = try TemporaryFolder()
            let card = root.url.appendingPathComponent("card"), moved = root.url.appendingPathComponent("moved")
            try FileManager.default.createDirectory(at: card, withIntermediateDirectories: false)
            var film = Film(rate: FrameRate(24, 1))
            for (name, frames) in [("a.mov", 30), ("b.mp4", 20)] {
                let url = card.appendingPathComponent(name)
                try await TestClips.write(to: url, frames: frames, width: 512, height: 270, fps: 24)
                try film.apply(.append(try await openClip(url), start: 2, count: frames - 4))
            }
            let data = try FilmFile.data(for: film)
            try FileManager.default.moveItem(at: card, to: moved)
            return (root, try #require(try FilmFile.film(from: data)), moved)
        }

        private func folder(_ root: TemporaryFolder, _ name: String) throws -> URL {
            let url = root.url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }

        @Test func clipsThatAreGoneAreListed() async throws {
            let (root, film, _) = try await movedFilm()
            let missing = await missingClips(of: film)
            #expect(missing.map(\.clip.name) == ["a.mov", "b.mp4"])
            #expect(missing.allSatisfy { $0.reason.hasPrefix("Not found in ") })
            withExtendedLifetime(root) {}
        }

        @Test func movedClipsAreFoundInTheChosenFolderAndTheFilmUsesThem() async throws {
            let (root, loaded, moved) = try await movedFilm()
            var film = loaded
            let before = film.segments
            let search = try await findClips(film.clips, in: moved)
            #expect(search.refused.isEmpty)
            for found in search.found {
                try film.apply(.relink(missing: found.missing.url, file: found.file))
            }
            #expect(await missingClips(of: film).isEmpty)
            #expect(film.segments.map(\.start) == before.map(\.start))
            #expect(film.segments.map(\.count) == before.map(\.count))
            #expect(film.clips.map { $0.url.deletingLastPathComponent().lastPathComponent } == ["moved", "moved"])
            withExtendedLifetime(root) {}
        }

        @Test func aFileWithTheRightNameAndAnotherLengthIsRefused() async throws {
            let (root, film, _) = try await movedFilm()
            let other = try folder(root, "other")
            try await TestClips.write(to: other.appendingPathComponent("a.mov"), frames: 48, width: 512, height: 270, fps: 24)

            let search = try await findClips(film.clips, in: other)

            #expect(search.found.isEmpty)
            #expect(search.refused.map(\.clip.name) == ["a.mov"])
            #expect(search.refused.first?.reason
                == "a.mov in other has another length: 00:02:00, the film's clip has 00:01:06.")
        }

        @Test func aFileOfAnotherSizeIsRefused() async throws {
            let (root, film, moved) = try await movedFilm()
            // The same pictures and length, one byte longer.
            let longer = try folder(root, "longer")
            let file = longer.appendingPathComponent("a.mov")
            try FileManager.default.copyItem(at: moved.appendingPathComponent("a.mov"), to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0]))
            try handle.close()
            // The same name and length, another picture size.
            let smaller = try folder(root, "smaller")
            try await TestClips.write(to: smaller.appendingPathComponent("a.mov"), frames: 30, width: 320, height: 180, fps: 24)

            let grown = try await findClips(film.clips, in: longer)
            let resized = try await findClips(film.clips, in: smaller)

            #expect(grown.found.isEmpty)
            #expect(grown.refused.first?.reason.contains("another file size") == true)
            #expect(resized.found.isEmpty)
            #expect(resized.refused.first?.reason.contains("another picture size") == true)
        }

        @Test func aFileThatDoesNotOpenIsRefused() async throws {
            let (root, film, _) = try await movedFilm()
            let broken = try folder(root, "broken")
            try Data("not a video".utf8).write(to: broken.appendingPathComponent("a.mov"))

            let search = try await findClips(film.clips, in: broken)

            #expect(search.found.isEmpty)
            #expect(search.refused.first?.reason.contains("cannot be opened") == true)
        }

        @Test func namesAreComparedTheWayMacOSDoesAndTheFolderMayBeALink() async throws {
            let (root, film, moved) = try await movedFilm()
            try FileManager.default.moveItem(at: moved.appendingPathComponent("a.mov"),
                                             to: moved.appendingPathComponent("A.MOV"))
            let link = root.url.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: moved)

            let search = try await findClips(film.clips, in: link)

            #expect(search.refused.isEmpty)
            #expect(search.found.map(\.file.name) == ["A.MOV", "b.mp4"])
        }

        @Test func anotherFileAtTheRecordedPlaceCountsAsMissing() async throws {
            let (root, film, _) = try await movedFilm()
            let card = try folder(root, "card")
            try await TestClips.write(to: card.appendingPathComponent("a.mov"), frames: 48, width: 512, height: 270, fps: 24)

            let missing = await missingClips(of: film)

            #expect(missing.map(\.clip.name) == ["a.mov", "b.mp4"])
            #expect(missing.first?.reason.contains("another length") == true)
        }

        @Test func theRelinkEditRefusesAFileThatDoesNotFit() async throws {
            let (root, loaded, _) = try await movedFilm()
            var film = loaded
            let other = try folder(root, "other").appendingPathComponent("a.mov")
            try await TestClips.write(to: other, frames: 48, width: 512, height: 270, fps: 24)
            let wrong = try await openClip(other)

            #expect(throws: Failure.self) { try film.apply(.relink(missing: loaded.clips[0].url, file: wrong)) }
            #expect(throws: Failure.self) { try film.apply(.relink(missing: other, file: wrong)) }
            #expect(film == loaded)
        }

        @Test func aFilmWithMissingClipsCanStillBeChangedAndSaved() async throws {
            let (root, loaded, _) = try await movedFilm()
            var film = loaded
            try film.apply(.setSize(FrameSize(width: 4096, height: 2160)))
            try film.apply(.append(film.clips[0], start: 0, count: 5))
            let url = root.url.appendingPathComponent("farm.videoedit")

            try await save(film, to: url)

            #expect(try FilmDocument(contentsOf: url, ofType: FilmDocument.type).film == film)
        }
    }
}
