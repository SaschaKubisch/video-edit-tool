import AVFoundation
import Foundation
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

/// The sound of the clips in the film's file, and what becomes of it when files move.
extension FilmFileTests {
    @MainActor struct SoundDocumentTests {
        init() { registerProfessionalFormats() }

        /// Two clips of a film in `card`, and three recordings in `recorder`.
        private func scene() async throws -> (root: TemporaryFolder, film: Film, a: Clip, b: Clip, wavs: [URL]) {
            let root = try TemporaryFolder()
            let card = root.url.appendingPathComponent("card"), recorder = root.url.appendingPathComponent("recorder")
            for folder in [card, recorder] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            var clips: [Clip] = []
            for name in ["a.mov", "b.mov"] {
                let url = card.appendingPathComponent(name)
                try await TestClips.write(to: url, frames: 48, width: 320, height: 180, fps: 24, sound: [0.2, 0.2])
                clips.append(try await openClip(url))
            }
            let wavs = ["one.wav", "two.wav", "three.wav"].map { recorder.appendingPathComponent($0) }
            for (index, wav) in wavs.enumerated() {
                try TestRecordings.write(TestRecordings.tone(seconds: 3 + Double(index), from: 0.5, to: 1), to: wav)
            }
            var film = try Film.adding(clips[0], to: nil)
            try film.apply(.append(clips[1], start: 0, count: 48))
            return (root, film, clips[0], clips[1], wavs)
        }

        private func json(_ url: URL) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }

        private func reopened(_ film: Film?, in root: TemporaryFolder) async throws -> FilmDocument {
            let url = root.url.appendingPathComponent("\(UUID().uuidString).videoedit")
            try await save(film, to: url)
            return try FilmDocument(contentsOf: url, ofType: FilmDocument.type)
        }

        private func heard(_ film: Film) async throws -> Set<String> {
            let composed = try await composition(for: film)
            let tracks = try await composed.composition.loadTracks(withMediaType: .audio)
            return Set(tracks.flatMap { ($0 as? AVCompositionTrack)?.segments ?? [] }
                .compactMap { $0.sourceURL?.lastPathComponent })
        }

        @Test func everySoundChoiceIsSavedAndOpenedAgain() async throws {
            var (root, film, a, b, wavs) = try await scene()
            let loose = URL(fileURLWithPath: "/clips/c.mov"), none = URL(fileURLWithPath: "/clips/d.mov")
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .seconds(0.25), certainty: 0.75),
                b.url: SoundMatch(recording: wavs[1], measured: .failed("The sound is silent."), certainty: 0.5),
                loose: SoundMatch(recording: wavs[0], measured: .seconds(-1.5), certainty: 1),
                none: nil,
            ])))
            try film.apply(.sound(.type(clip: a.url, offset: -0.125)))
            try film.apply(.sound(.choose(clip: loose, recording: wavs[2], measured: .failed("Too short."))))

            let opened = try #require(try await reopened(film, in: root).film)

            #expect(opened.sounds == film.sounds)
            #expect(opened == film)
            #expect(opened.sounds.used(for: a.url) == UsedSound(recording: wavs[0], offset: -0.125))
            #expect(opened.sounds[a.url]?.match?.measured == .seconds(0.25))
            // The same sound, without matching again.
            #expect(try await heard(opened) == heard(film))
            #expect(try await heard(opened).contains("one.wav"))
        }

        /// The confirmation of an uncertain match is saved with the film.
        @Test func aConfirmationIsSavedAndAnUnconfirmedMatchStaysSo() async throws {
            var (root, film, a, b, wavs) = try await scene()
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .seconds(0.25), certainty: unclearOffset),
                b.url: SoundMatch(recording: wavs[1], measured: .seconds(0.5), certainty: 0.1),
            ])))
            try film.apply(.sound(.confirm(clip: a.url)))

            let opened = try #require(try await reopened(film, in: root).film)

            #expect(opened == film)
            #expect(opened.sounds.used(for: a.url) == UsedSound(recording: wavs[0], offset: 0.25))
            #expect(opened.sounds.used(for: b.url) == nil && opened.sounds[b.url]?.isUnconfirmed == true)
            #expect(try await heard(opened).contains("one.wav"))
            #expect(!(try await heard(opened)).contains("two.wav"))
        }

        @Test func aFailedMeasurementIsSavedAsFailedAndNeverAsZero() async throws {
            var (root, film, a, _, wavs) = try await scene()
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .failed("The sound is silent."), certainty: 0.5),
            ])))
            let url = root.url.appendingPathComponent("failed.videoedit")
            try await save(film, to: url)

            let file = try json(url)
            #expect(file["version"] as? Int == 1)
            let entry = try #require((file["sounds"] as? [[String: Any]])?.first)
            let match = try #require(entry["match"] as? [String: Any])
            #expect(match["failed"] as? String == "The sound is silent.")
            #expect(match["offset"] == nil)
            let opened = try #require(try FilmDocument(contentsOf: url, ofType: FilmDocument.type).film)
            #expect(opened.sounds[a.url]?.measured == .failed("The sound is silent."))
            #expect(opened.sounds.used(for: a.url) == nil)
        }

        @Test func whatIsSetBeforeTheFirstClipIsSaved() async throws {
            let (_, _, a, _, wavs) = try await scene()
            let out = try folderOfItsOwn()
            var book = SoundBook()
            try book.apply(.choose(clip: a.url, recording: wavs[2], measured: .seconds(0.5)))
            try book.apply(.type(clip: a.url, offset: 1.25))
            let document = FilmDocument()
            document.looseSounds = book
            #expect(!document.isBlank, "a hand setting is something that could be lost")
            let url = out.url.appendingPathComponent("empty.videoedit")
            try await document.save(to: url, ofType: FilmDocument.type, for: .saveAsOperation)

            let opened = try FilmDocument(contentsOf: url, ofType: FilmDocument.type)

            #expect(opened.film == nil)
            #expect(opened.looseSounds == book)
        }

        @Test func aRelinkedClipKeepsItsSound() async throws {
            var (root, film, a, _, wavs) = try await scene()
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .seconds(0.25), certainty: 1),
            ])))
            try film.apply(.sound(.type(clip: a.url, offset: 0.375)))
            let moved = root.url.appendingPathComponent("moved")
            try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: a.url, to: moved.appendingPathComponent("a.mov"))
            let found = try await openClip(moved.appendingPathComponent("a.mov"))

            try film.apply(.relink(missing: a.url, file: found))

            #expect(film.sounds[a.url] == nil)
            #expect(film.sounds.used(for: found.url) == UsedSound(recording: wavs[0], offset: 0.375))
            #expect(try await heard(film).contains("one.wav"))
        }

        @Test func aRecordingThatMovedIsListedAndFoundAgain() async throws {
            var (root, film, a, b, wavs) = try await scene()
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .seconds(0.25), certainty: 1),
                b.url: SoundMatch(recording: wavs[1], measured: .failed("silent"), certainty: 1),
            ])))
            #expect(missingRecordings(of: film).isEmpty)
            let moved = root.url.appendingPathComponent("moved")
            try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: wavs[0], to: moved.appendingPathComponent("one.wav"))
            var opened = try #require(try await reopened(film, in: root).film)

            // Only the recording the film plays from is missed.
            let missing = missingRecordings(of: opened)
            #expect(missing.map(\.url) == [wavs[0]])
            #expect(missing.first?.reason.hasPrefix("Not found in ") == true)
            // It never plays the camera sound in its place.
            await #expect(throws: (any Error).self) { try await composition(for: opened) }
            // It can still be changed.
            try opened.apply(.setSize(FrameSize(width: 1280, height: 720)))

            let other = root.url.appendingPathComponent("other")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            try TestRecordings.write(TestRecordings.tone(seconds: 9, from: 0, to: 1),
                                     to: other.appendingPathComponent("one.wav"))
            let wrong = try findRecordings(missing, in: other)
            #expect(wrong.found.isEmpty)
            #expect(wrong.refused.first?.reason.contains("another file size") == true)
            #expect(throws: (any Error).self) {
                try opened.apply(.sound(.relink(missing: wavs[0], file: other.appendingPathComponent("one.wav"))))
            }

            let search = try findRecordings(missing, in: moved)
            for found in search.found {
                try opened.apply(.sound(.relink(missing: found.missing, file: found.file)))
            }
            #expect(missingRecordings(of: opened).isEmpty)
            #expect(opened.sounds.used(for: a.url)?.recording.deletingLastPathComponent().lastPathComponent == "moved")
            #expect(try await heard(opened).contains("one.wav"))
        }

        @Test func anotherFileAtTheRecordingsPlaceIsNotPlayed() async throws {
            var (root, film, a, _, wavs) = try await scene()
            try film.apply(.sound(.matched([
                a.url: SoundMatch(recording: wavs[0], measured: .seconds(0.25), certainty: 1),
            ])))
            try TestRecordings.write(TestRecordings.tone(seconds: 9, from: 0, to: 1), to: wavs[0])

            #expect(missingRecordings(of: film).first?.reason.contains("another file size") == true)
            await #expect(throws: (any Error).self) { try await composition(for: film) }
            withExtendedLifetime(root) {}
        }

        @Test(arguments: ["take.flac", "take.aiff", "take.AIF"])
        func theFilmIsNotSavedBesideARecordingOfAnyKind(name: String) async throws {
            let (root, film, _, _, _) = try await scene()
            let folder = root.url.appendingPathComponent("audio")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("sound".utf8).write(to: folder.appendingPathComponent(name))
            let before = try tree(folder)

            await #expect(throws: (any Error).self) {
                try await save(film, to: folder.appendingPathComponent("farm.videoedit"))
            }
            #expect(try tree(folder) == before)
        }
    }
}
