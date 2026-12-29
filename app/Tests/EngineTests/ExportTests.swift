import AVFoundation
import Testing
import TestClips
@testable import Engine

struct ExportTests {
    init() { registerProfessionalFormats() }

    @Test(arguments: [FrameSize(width: 3840, height: 2160), FrameSize(width: 4096, height: 2160)])
    func theFilmIsWrittenAtItsFullSizeWithEveryFrame(size: FrameSize) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let a = try await generated(clips, "a.mov", width: 512, height: 270)
        let b = try await generated(clips, "b.mov", width: 512, height: 215)
        var film = Film(rate: a.rate, size: size)
        try film.apply(.append(a, start: 3, count: 7))
        try film.apply(.append(b, start: 0, count: 6))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let written = try await Written(target)
        #expect(written.width == size.width && written.height == size.height)
        #expect(written.frames == 13)
        #expect(abs(written.seconds - 13.0 / 24) < 0.001)
        #expect(written.codec == "avc1")
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.url.path) == ["film.mp4"])
    }

    @Test func aBroadcastRateKeepsEveryFrame() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let a = try await generated(clips, "a.mov", frames: 40, fps: 30)
        var film = Film(rate: a.rate, size: FrameSize(width: 512, height: 270))
        try film.apply(.append(a, start: 0, count: 40))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let written = try await Written(target)
        #expect(written.frames == 40 && written.width == 512)
    }

    @Test func theSoundIsWrittenAsStereoAACInStepWithThePicture() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let silent = try await generated(clips, "silent.mov")
        let loud = try await generated(clips, "loud.mov", sound: [0.5, 0.25])
        var film = Film(rate: silent.rate, size: FrameSize(width: 512, height: 270))
        try film.apply(.append(silent, start: 0, count: 24))
        try film.apply(.append(loud, start: 0, count: 24))
        try film.apply(.append(silent, start: 0, count: 24))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let heard = try #require(try await Heard(target))
        #expect(heard.codec == kAudioFormatMPEG4AAC && heard.channels == 2)
        #expect(abs(heard.seconds - 3) < 0.05, "\(heard.seconds)")
        // Silence, then the tone in the second second, then silence.
        #expect(heard.loudness(channel: 0, from: 0.1, to: 0.9) < 0.01)
        #expect(abs(heard.loudness(channel: 0, from: 1.1, to: 1.9) - 0.354) < 0.03)
        #expect(abs(heard.loudness(channel: 1, from: 1.1, to: 1.9) - 0.177) < 0.03)
        #expect(heard.loudness(channel: 0, from: 2.1, to: 2.9) < 0.01)
    }
}
