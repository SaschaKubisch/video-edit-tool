import AppKit
import TestClips
import Testing
@testable import Engine
@testable import FilmDocuments

/// The tests of the film's file, one at a time: each makes its own clips and saves on the main
/// thread, and many at once starve the playback tests that run beside them.
@Suite(.serialized) enum FilmFileTests {}

/// A folder to write a film or an export into that no other program writes into. The app
/// refuses to write below a folder that holds recordings, and other programs leave .wav files
/// in the system's temporary folder, so this one lies in the package's build folder.
func folderOfItsOwn() throws -> TemporaryFolder {
    let package = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try TemporaryFolder(in: package.appendingPathComponent(".build/test-folders"))
}

/// A film that uses every field of the file: two clips of different shapes, one with sound,
/// three pieces that do not start at the first frame, and a size that is not the new one.
func filmWithEveryField(in folder: TemporaryFolder) async throws -> Film {
    let a = try await generated(folder, "a.mov", frames: 30, sound: [0.2, 0.2])
    let b = try await generated(folder, "b.mp4", width: 640, height: 360, frames: 20)
    var film = Film(rate: a.rate)
    try film.apply(.append(a, start: 3, count: 10))
    try film.apply(.append(b, start: 0, count: 20))
    try film.apply(.append(a, start: 25, count: 5))
    try film.apply(.setSize(FrameSize(width: 4096, height: 2160)))
    return film
}

/// Saves the film as a document in `url`, the way the app's Save does.
@MainActor func save(_ film: Film?, to url: URL, operation: NSDocument.SaveOperationType = .saveAsOperation,
                     protecting protected: [URL] = []) async throws {
    let document = FilmDocument()
    document.film = film
    document.protected = { protected }
    try await document.save(to: url, ofType: FilmDocument.type, for: operation)
}
