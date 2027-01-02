import AVFoundation
import Testing
import TestClips
@testable import Engine

extension OneAtATime {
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
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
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

    /// Every channel count goes to stereo: the odd channels (1, 3, ...) left, the even ones
    /// right, added up. A single channel goes to both sides.
    @Test(arguments: [
        ([0.3], 0.3, 0.3),
        ([0.25, 0.125, 0.25, 0, 0.125, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.125], 0.625, 0.25),
    ])
    func soundOfAnyChannelCountIsMixedToStereo(sound: [Double], left: Double, right: Double) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let clip = try await generated(clips, "a.mov", sound: sound)
        var film = Film(rate: clip.rate, size: FrameSize(width: 512, height: 270))
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        try film.apply(.append(clip, start: 0, count: 24))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let heard = try #require(try await Heard(target))
        #expect(heard.channels == 2)
        let rms = 1 / 2.0.squareRoot()
        #expect(abs(heard.loudness(channel: 0, from: 0.1, to: 0.9) - left * rms) < 0.02)
        #expect(abs(heard.loudness(channel: 1, from: 0.1, to: 0.9) - right * rms) < 0.02)
    }

    /// Clips with different channel counts in one film.
    @Test func clipsWithDifferentChannelCountsMakeOneStereoSound() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let stereo = try await generated(clips, "stereo.mov", sound: [0.5, 0])
        let many = try await generated(clips, "many.mov", sound: [0, 0.5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        var film = Film(rate: stereo.rate, size: FrameSize(width: 512, height: 270))
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        try film.apply(.append(stereo, start: 0, count: 24))
        try film.apply(.append(many, start: 0, count: 24))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let heard = try #require(try await Heard(target))
        #expect(heard.loudness(channel: 0, from: 0.1, to: 0.9) > 0.3)
        #expect(heard.loudness(channel: 1, from: 0.1, to: 0.9) < 0.02)
        #expect(heard.loudness(channel: 0, from: 1.1, to: 1.9) < 0.02)
        #expect(heard.loudness(channel: 1, from: 1.1, to: 1.9) > 0.3)
    }

    /// Blackmagic's benchmark clip has 16 sound channels; Apple's export preset failed on
    /// it with error -11855. Skipped, and shown as skipped, where it is not installed.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: blackmagicBenchmark.path)))
    func theSixteenChannelSampleExports() async throws {
        let out = try TemporaryFolder()
        let clip = try await openClip(blackmagicBenchmark)
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: clip.frameCount))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let written = try await Written(target)
        #expect(written.frames == clip.frameCount && written.width == 3840 && written.height == 2160)
        let heard = try #require(try await Heard(target))
        #expect(heard.codec == kAudioFormatMPEG4AAC && heard.channels == 2)
    }

    /// A cut of two one-frame pieces: both frames are written. In the braw test, Apple's
    /// export preset wrote one of them.
    @Test func aCutOfTwoOneFramePiecesHasTwoFrames() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let a = try await generated(clips, "a.mov")
        var film = Film(rate: a.rate, size: FrameSize(width: 512, height: 270))
        try film.apply(.append(a, start: 5, count: 1))
        try film.apply(.append(a, start: 5, count: 1))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let written = try await Written(target)
        #expect(written.frames == 2)
    }

    /// The case the frame was lost in: two copies of Blackmagic's one-frame sample, in a
    /// film of another size and in a film of its own size.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: blackmagicSample.path)),
          arguments: [FrameSize(width: 3840, height: 2160), FrameSize(width: 4608, height: 2592)])
    func twoCopiesOfTheOneFrameSampleHaveTwoFrames(size: FrameSize) async throws {
        let out = try TemporaryFolder()
        let clip = try await openClip(blackmagicSample)
        #expect(clip.frameCount == 1)
        var film = Film(rate: clip.rate, size: size)
        try film.apply(.append(clip, start: 0, count: 1))
        try film.apply(.append(clip, start: 0, count: 1))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let written = try await Written(target)
        #expect(written.frames == 2 && written.width == size.width)
    }

    // A stopped or refused export.

    private func names(_ folder: TemporaryFolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
    }

    private func shortFilm(_ clips: TemporaryFolder, frames: Int = 24) async throws -> Film {
        let clip = try await generated(clips, "a.mov", frames: frames)
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: frames))
        return film
    }

    @Test(arguments: [false, true])
    func aCancelledExportLeavesNothingAndKeepsTheOldFile(oldFile: Bool) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await shortFilm(clips, frames: 240)
        let target = out.url.appendingPathComponent("film.mp4")
        if oldFile { try Data("the old film".utf8).write(to: target) }

        let (started, start) = AsyncStream.makeStream(of: Double.self)
        let task = Task {
            try await export(film, to: target, replace: oldFile) { start.yield($0) }
        }
        for await fraction in started {
            #expect(fraction > 0 && fraction < 1)
            break
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try names(out) == (oldFile ? ["film.mp4"] : []))
        if oldFile { #expect(try Data(contentsOf: target) == Data("the old film".utf8)) }
    }

    @Test func progressRunsUpToTheWholeFilm() async throws {
        let clips = try TemporaryFolder(), out = try folderOfItsOwn()
        let film = try await shortFilm(clips)
        let (stream, continuation) = AsyncStream.makeStream(of: Double.self)

        try await export(film, to: out.url.appendingPathComponent("film.mp4")) { continuation.yield($0) }
        continuation.finish()

        var fractions: [Double] = []
        for await fraction in stream { fractions.append(fraction) }
        #expect(fractions.count == 24 && fractions == fractions.sorted() && fractions.last == 1)
    }

    @Test func anExistingFileIsReplacedOnlyWhenAsked() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await shortFilm(clips)
        let target = out.url.appendingPathComponent("film.mp4")
        try Data("the old film".utf8).write(to: target)

        await #expect(throws: Failure.self) { try await export(film, to: target) }
        #expect(try Data(contentsOf: target) == Data("the old film".utf8))

        try await export(film, to: target, replace: true)
        #expect(try await Written(target).frames == 24)
        #expect(try names(out) == ["film.mp4"])
    }

    @Test func tooLittleFreeSpaceIsRefusedBeforeAnythingIsWritten() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await shortFilm(clips)
        let target = out.url.appendingPathComponent("film.mp4")
        // One second of film at about 45 Mbit/s is about 6 MB.
        #expect((6_000_000...10_000_000).contains(exportBytes(film)))

        let error = await #expect(throws: Failure.self) {
            try await export(film, to: target, freeSpace: { _ in 5_000_000 })
        }

        #expect(error?.description.contains("free") == true, "\(error?.description ?? "")")
        #expect(try names(out) == [])
        #expect(freeSpace(at: out.url) > 0)
    }

    /// Invariant I1. Each target lies in a folder with originals, so nothing may be written.
    @Test func aTargetInAFolderWithOriginalsIsRefused() async throws {
        let root = try TemporaryFolder()
        let files = FileManager.default
        func folder(_ name: String, holding file: String? = nil) throws -> URL {
            let url = root.url.appendingPathComponent(name)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            if let file { try Data("an original".utf8).write(to: url.appendingPathComponent(file)) }
            return url
        }
        let clipFolder = try folder("Clips")
        try await TestClips.write(to: clipFolder.appendingPathComponent("a.mov"), frames: 24, width: 512, height: 270, fps: 24)
        let clip = try await openClip(clipFolder.appendingPathComponent("a.mov"))
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: 24))
        let opened = try folder("Opened")
        let camera = try folder("Camera", holding: "A001.braw")
        let recorder = try folder("Recorder", holding: "ZOOM0001.WAV")
        let link = root.url.appendingPathComponent("link")
        try files.createSymbolicLink(at: link, withDestinationURL: clipFolder)
        let targets = [
            clipFolder.appendingPathComponent("film.mp4"),
            clipFolder.appendingPathComponent("a.mov"),
            try folder("Clips/sub").appendingPathComponent("film.mp4"),
            link.appendingPathComponent("film.mp4"),
            opened.appendingPathComponent("film.mp4"),
            camera.appendingPathComponent("film.mp4"),
            try folder("Camera/exports").appendingPathComponent("film.mp4"),
            recorder.appendingPathComponent("film.mp4"),
        ]
        let before = try tree(root.url)

        for target in targets {
            #expect(refusal(for: target, of: film, protecting: [opened]) != nil, "\(target.path)")
            await #expect(throws: Failure.self, "\(target.path)") {
                try await export(film, to: target, protecting: [opened], replace: true)
            }
        }
        #expect(try tree(root.url) == before)

        let elsewhere = try folder("Films")
        #expect(refusal(for: elsewhere.appendingPathComponent("film.mp4"), of: film, protecting: [opened]) == nil)
        #expect(refusal(for: elsewhere.appendingPathComponent("film.mov"), of: film, protecting: []) != nil)
        #expect(refusal(for: root.url.appendingPathComponent("none/film.mp4"), of: film, protecting: []) != nil)
    }

    /// Invariant I1: exporting changes nothing in the folder of the originals.
    @Test func exportingChangesNoOriginal() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let clip = try await generated(clips, "a.mov", sound: [0.5, 0.5])
        var film = Film(rate: clip.rate, size: FrameSize(width: 512, height: 270))
        try film.apply(.append(clip, start: 0, count: 24))
        let before = try tree(clips.url)

        try await export(film, to: out.url.appendingPathComponent("film.mp4"), protecting: [clips.url])

        #expect(try tree(clips.url) == before)
    }

    /// The film the timeline builds, clip after clip, exports with every placed frame.
    @Test func theFilmBuiltOnTheTimelineExportsWithTheFramesOfItsPlacements() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        var film = try Film.adding(try await generated(clips, "a.mov", frames: 20), to: nil)
        film = try Film.adding(try await generated(clips, "b.mov", height: 215, frames: 11), to: film)
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let placed = try #require(film.placements.last.map { $0.start + $0.segment.count })
        let written = try await Written(target)
        #expect(placed == 31 && written.frames == placed)
        #expect(written.width == 3840 && written.height == 2160)
    }
}
}
