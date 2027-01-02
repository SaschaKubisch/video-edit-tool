import Foundation
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

/// The film's file: what is in it, that nothing is lost, and what is refused.
extension FilmFileTests {
    @MainActor struct DocumentTests {
        init() { registerProfessionalFormats() }

        private func json(_ url: URL) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }

        private func write(_ object: [String: Any], to url: URL) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }

        /// Opens the file and returns the sentence it is refused with. The file must stay as it is.
        private func refusalOfOpening(_ url: URL) throws -> String {
            let before = try Data(contentsOf: url)
            var reason = ""
            do {
                _ = try FilmDocument(contentsOf: url, ofType: FilmDocument.type)
                Issue.record("\(url.lastPathComponent) was opened")
            } catch {
                reason = (error as? Failure)?.description ?? error.localizedDescription
            }
            #expect(try Data(contentsOf: url) == before)
            return reason
        }

        @Test func aFilmWithEveryFieldIsSavedAndOpenedAgainUnchanged() async throws {
            let clips = try TemporaryFolder(), out = try TemporaryFolder()
            let film = try await filmWithEveryField(in: clips)
            let url = out.url.appendingPathComponent("farm.videoedit")

            try await save(film, to: url)
            let opened = try FilmDocument(contentsOf: url, ofType: FilmDocument.type)

            #expect(opened.film == film)
            #expect(opened.film?.segments.map(\.start) == [3, 0, 25])
            #expect(opened.film?.clips.map(\.bytes).allSatisfy { $0 > 0 } == true)
            #expect(!opened.isDocumentEdited)

            // Saving what was opened gives the same bytes: nothing changes on the way.
            let again = out.url.appendingPathComponent("again.videoedit")
            try await save(opened.film, to: again)
            #expect(try Data(contentsOf: again) == Data(contentsOf: url))
        }

        @Test func theFileHoldsChoicesAndAFormatVersionAndNothingComputed() async throws {
            let clips = try TemporaryFolder(), out = try TemporaryFolder()
            let url = out.url.appendingPathComponent("farm.videoedit")
            try await save(try await filmWithEveryField(in: clips), to: url)

            let file = try json(url)
            #expect(file.keys.sorted() == ["clips", "format", "rate", "segments", "size", "version"])
            #expect(file["version"] as? Int == 1)
            let sources = try #require(file["clips"] as? [[String: Any]])
            #expect(sources.count == 2, "a clip used twice is listed once")
            #expect(sources[0].keys.sorted() == ["bytes", "frames", "height", "path", "sound", "width"])
            let segments = try #require(file["segments"] as? [[String: Any]])
            #expect(segments[0].keys.sorted() == ["clip", "count", "id", "start"])
        }

        /// A property added to the film must be added to the file, or saving loses it.
        @Test func everyStoredPropertyOfAFilmIsOneTheFileKnows() {
            #expect(Mirror(reflecting: Film(rate: FrameRate(25, 1))).children.compactMap(\.label).sorted()
                == ["colour", "levels", "nextSegment", "rate", "segments", "size", "sounds"])
            let clip = Clip(url: URL(fileURLWithPath: "/a.mov"), frameCount: 1, rate: FrameRate(25, 1), width: 2,
                            height: 2, hasAudio: false)
            #expect(Mirror(reflecting: Segment(id: 1, clip: clip, start: 0, count: 1)).children.compactMap(\.label).sorted()
                == ["clip", "count", "crossfade", "framing", "id", "start"])
            #expect(Mirror(reflecting: clip).children.compactMap(\.label).sorted()
                == ["bytes", "frameCount", "hasAudio", "height", "rate", "url", "variable", "width"])
        }

        @Test func aDuplicateIsANewUnsavedDocumentWithTheSameFilm() async throws {
            let clips = try TemporaryFolder(), out = try TemporaryFolder()
            let document = FilmDocument()
            document.film = try await filmWithEveryField(in: clips)
            try await document.save(to: out.url.appendingPathComponent("farm.videoedit"), ofType: FilmDocument.type,
                                    for: .saveAsOperation)

            let copy = try #require(try document.duplicate() as? FilmDocument)
            defer { copy.close() }

            #expect(copy.film == document.film)
            #expect(copy.fileURL == nil && copy.isDocumentEdited)
            #expect(copy.displayName == "farm copy")
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.url.path) == ["farm.videoedit"])
        }

        @Test func aFilmWithoutClipsIsSavedAndOpened() async throws {
            let out = try TemporaryFolder()
            let url = out.url.appendingPathComponent("empty.videoedit")
            try await save(nil, to: url)
            #expect(try FilmDocument(contentsOf: url, ofType: FilmDocument.type).film == nil)
        }

        @Test func aFileOfANewerVersionIsRefusedAndLeftAsItIs() async throws {
            let clips = try TemporaryFolder(), out = try TemporaryFolder()
            let url = out.url.appendingPathComponent("newer.videoedit")
            try await save(try await filmWithEveryField(in: clips), to: url)
            var file = try json(url)
            file["version"] = 2
            file["segments"] = "something else entirely"
            try write(file, to: url)

            #expect(try refusalOfOpening(url)
                == "This film was saved by a newer version of the app. It was left as it is.")
        }

        @Test(arguments: ["top", "clips", "segments", "size"])
        func aFileWithAnUnknownFieldIsRefusedAndLeftAsItIs(place: String) async throws {
            let clips = try TemporaryFolder(), out = try folderOfItsOwn()
            let url = out.url.appendingPathComponent("unknown.videoedit")
            try await save(try await filmWithEveryField(in: clips), to: url)
            var file = try json(url)
            switch place {
            case "top": file["levels"] = [1, 2]
            case "size":
                var size = try #require(file["size"] as? [String: Any])
                size["levels"] = 1
                file["size"] = size
            default:
                var list = try #require(file[place] as? [[String: Any]])
                list[list.count - 1]["levels"] = 1
                file[place] = list
            }
            try write(file, to: url)

            #expect(try refusalOfOpening(url)
                == "This film holds \"levels\", which this version of the app does not know. It was left as it is.")
        }

        @Test(arguments: ["not a film", "{}", "{\"format\":\"video-edit-film\",\"version\":1}"])
        func aFileThatIsNoFilmIsRefused(content: String) throws {
            let out = try TemporaryFolder()
            let url = out.url.appendingPathComponent("odd.videoedit")
            try Data(content.utf8).write(to: url)
            #expect(try refusalOfOpening(url).hasSuffix("."))
        }
    }
}
