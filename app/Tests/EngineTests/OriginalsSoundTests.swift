import Testing
import TestClips
@testable import Engine

/// Invariant I1 for the sound: matching, measuring and playing with a recording only read.
extension OriginalsTests {
    @Test func matchingTheSoundChangesNothingInTheFolder() async throws {
        let folder = try TemporaryFolder()
        let clip = folder.url.appendingPathComponent("a.mov")
        try await TestClips.write(to: clip, frames: 72, width: 160, height: 90, fps: 24,
                                  track: TestRecordings.claps(at: [0.5, 1.4, 2.2], seconds: 3))
        let wav = folder.url.appendingPathComponent("a.wav")
        try TestRecordings.write(TestRecordings.claps(at: [0.8, 1.7, 2.5], seconds: 3, seed: 2), to: wav)
        let before = try tree(folder.url)

        let opened = try await openClip(clip)
        let matching = try await matchSounds([opened], with: try recordingFiles(in: folder.url))
        _ = await measureOffset(of: opened, in: wav)
        var film = try Film.preview(of: opened)
        try film.apply(.sound(.matched(matching.matches)))
        #expect(film.sounds.used(for: opened.url) != nil)
        _ = try await composition(for: film)

        #expect(try tree(folder.url) == before)
    }
}
